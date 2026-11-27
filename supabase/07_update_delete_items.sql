-- =====================================================================
-- Update 4: deleting menu items, recipes and raw materials (27 Nov 2026)
-- For a Supabase project set up before this date. Run 04, 05 and 06 first if you have not already.
-- Run it once in the Supabase SQL Editor. Running it a second time does no harm.
-- =====================================================================
begin;

alter table public.recipes add column if not exists active boolean not null default true;

create or replace function private.prepared_rows()
returns table (id uuid, name text, yield_unit text, keeps_days int, ready_qty numeric, produced_today numeric,
               sold_today numeric, wasted_today numeric, old_qty numeric, on_menu boolean, last_cooked timestamptz)
language sql stable security definer set search_path = public as $$
  select r.id, r.name, r.yield_unit, r.keeps_days, r.ready_qty,
         coalesce(t.produced, 0), coalesce(t.sold, 0), coalesce(t.wasted, 0),
         greatest(0, r.ready_qty - coalesce(f.fresh, 0)),
         exists (select 1 from public.menu_item_components c join public.menu_items m on m.id = c.menu_item_id and m.active
                  where c.recipe_id = r.id),
         (select max(created_at) from public.prepared_movements pm where pm.recipe_id = r.id and pm.type = 'produce')
    from public.recipes r
    left join lateral (
      select sum(quantity) filter (where type = 'produce') as produced,
             -sum(quantity) filter (where type in ('sale','void_return')) as sold,
             -sum(quantity) filter (where type = 'write_off') as wasted
        from public.prepared_movements pm
       where pm.recipe_id = r.id and pm.created_at >= (private.today()::timestamp at time zone 'Africa/Lagos')) t on true
    left join lateral (
      select sum(quantity) as fresh from public.prepared_movements pm
       where pm.recipe_id = r.id and pm.type = 'produce'
         and pm.created_at >= ((private.today() - r.keeps_days + 1)::timestamp at time zone 'Africa/Lagos')) f on true
   where not r.made_to_order and r.active
     and (r.ready_qty <> 0 or t.produced is not null or t.sold is not null
          or exists (select 1 from public.menu_item_components c join public.menu_items m on m.id = c.menu_item_id and m.active
                      where c.recipe_id = r.id))
$$;

create or replace function public.delete_item(p_kind text, p_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_name text; v_users text;
begin
  if not public.is_office() then raise exception 'Not allowed'; end if;
  if p_kind = 'menu' then
    select name into v_name from public.menu_items where id = p_id for update;
    if not found then return jsonb_build_object('result', 'gone'); end if;
    if exists (select 1 from public.sale_lines where menu_item_id = p_id) then
      update public.menu_items set active = false where id = p_id;
      return jsonb_build_object('result', 'hidden', 'message',
        v_name || ' has past sales, so it was taken off the menu instead. Its sales stay in the reports.');
    end if;
    delete from public.menu_items where id = p_id;
    return jsonb_build_object('result', 'deleted', 'message', v_name || ' deleted');

  elsif p_kind = 'recipe' then
    select name into v_name from public.recipes where id = p_id for update;
    if not found then return jsonb_build_object('result', 'gone'); end if;
    select string_agg(distinct m.name, ', ') into v_users
      from public.menu_item_components c join public.menu_items m on m.id = c.menu_item_id where c.recipe_id = p_id;
    if v_users is not null then
      raise exception '% is used by the menu item(s): %. Remove it from those items first (Menu and Prices > item > Made from).', v_name, v_users;
    end if;
    select string_agg(distinct r.name, ', ') into v_users
      from public.recipe_lines l join public.recipes r on r.id = l.recipe_id where l.sub_recipe_id = p_id and r.active;
    if v_users is not null then
      raise exception '% is used inside the recipe(s): %. Remove that line from those recipes first.', v_name, v_users;
    end if;
    if exists (select 1 from public.prepared_movements where recipe_id = p_id) then
      if (select ready_qty from public.recipes where id = p_id) <> 0 then
        raise exception 'The kitchen still has % recorded. Ask the kitchen to write it off or count it to zero first.', v_name;
      end if;
      update public.recipes set active = false where id = p_id;
      return jsonb_build_object('result', 'hidden', 'message',
        v_name || ' has kitchen records, so it was hidden instead. Its records stay in the reports.');
    end if;
    delete from public.recipes where id = p_id;
    return jsonb_build_object('result', 'deleted', 'message', v_name || ' deleted');

  elsif p_kind = 'material' then
    select name into v_name from public.materials where id = p_id for update;
    if not found then return jsonb_build_object('result', 'gone'); end if;
    select string_agg(distinct r.name, ', ') into v_users
      from public.recipe_lines l join public.recipes r on r.id = l.recipe_id where l.material_id = p_id and r.active;
    if v_users is not null then
      raise exception '% is used in the recipe(s): %. Remove that line from those recipes first.', v_name, v_users;
    end if;
    select string_agg(distinct m.name, ', ') into v_users
      from public.menu_item_components c join public.menu_items m on m.id = c.menu_item_id where c.material_id = p_id;
    if v_users is not null then
      raise exception '% is sold as part of: %. Remove it from those menu items first.', v_name, v_users;
    end if;
    if exists (select 1 from public.stock_movements where material_id = p_id)
       or exists (select 1 from public.recipe_lines where material_id = p_id) then
      if (select stock_qty from public.materials where id = p_id) <> 0 then
        raise exception 'The store still has % in stock. Count it to zero first (Stock > Count).', v_name;
      end if;
      update public.materials set active = false where id = p_id;
      return jsonb_build_object('result', 'hidden', 'message',
        v_name || ' has stock records, so it was hidden instead. Its records stay in the reports.');
    end if;
    delete from public.materials where id = p_id;
    return jsonb_build_object('result', 'deleted', 'message', v_name || ' deleted');
  end if;
  raise exception 'Unknown item type';
end $$;

create or replace function public.restore_recipe(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_office() then raise exception 'Not allowed'; end if;
  update public.recipes set active = true where id = p_id;
end $$;

revoke execute on all functions in schema public from anon, public;
revoke execute on all functions in schema private from anon, authenticated, public;
grant execute on all functions in schema public to authenticated;

commit;

select 'Update 4 installed: deleting menu items, recipes and raw materials' as result;
