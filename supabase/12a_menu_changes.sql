-- =====================================================================
-- 12a (optional, 12 Dec 2026): menu changes asked for on 12 Dec. Run AFTER 12_update_till_options.sql.
-- Run it once in the Supabase SQL Editor. Running it again does no harm. The table at the end lists what changed.
--
--  1. Soup + Swallow combos (for example "Semo + Egusi") are replaced:
--     each swallow becomes its own item, served with a soup of the customer's choice at no charge,
--     and each soup becomes its own item at N0 (set a price later if staff or customers buy soup alone).
--     Combos that were never sold are deleted; combos with sales are hidden so old receipts and reports keep them.
--  2. Bottled Coke, Coca-Cola, Sprite and Fanta are set to N400.
--  3. Egg: N350 on its own, N300 each (up to 2) with each plate of Noodles.
-- Anything it cannot work out on its own is listed at the end for you to set in Menu and Prices.
-- =====================================================================
begin;

do $$ begin
  if not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'menu_items' and column_name = 'with_soup') then
    raise exception 'Run 12_update_till_options.sql first, then run this file again. Nothing was changed.';
  end if;
end $$;

-- The list of changes is kept in a small table so the SQL Editor can show it at the end.
create table if not exists private.menu_changes_12a (n serial, what text);
truncate private.menu_changes_12a;

do $$
declare
  r record; v_sw uuid; v_soup uuid; v_item uuid; v_name text; v_n int;
  soup_words text := '(soup|egusi|ogbono|vegetable|ora|oha|bitter ?leaf|okra|okro|banga|afang|edikaikong|efo|miyan|kuka|ewedu|gbegiri|nsala|groundnut|draw)';
  swallow_words text := '(semo|semovita|akpu|fufu|garri|eba|pounded|poundo|amala|wheat|tuwo|starch|lafun)';
begin
  -- 1. Find the combos: two kitchen recipes, one soup and one swallow.
  for r in
    select m.id, m.name, m.price, m.sort_order,
           (select c.recipe_id from public.menu_item_components c join public.recipes x on x.id = c.recipe_id
             where c.menu_item_id = m.id and x.name ~* soup_words and x.name !~* swallow_words limit 1) as soup_id,
           (select c.recipe_id from public.menu_item_components c join public.recipes x on x.id = c.recipe_id
             where c.menu_item_id = m.id and x.name ~* swallow_words and x.name !~* soup_words limit 1) as swallow_id,
           (select count(*) from public.menu_item_components c where c.menu_item_id = m.id) as parts
      from public.menu_items m
     where m.active and not m.with_soup and not m.is_soup
       and (m.category = 'Soup & Swallow' or m.name like '%+%')
       and (select count(*) from public.menu_item_components c where c.menu_item_id = m.id and c.recipe_id is not null) = 2
  loop
    if r.soup_id is null or r.swallow_id is null or r.parts <> 2 then
      insert into private.menu_changes_12a (what) values ('NOT CHANGED: ' || r.name || ' (could not tell the soup from the swallow; set it up by hand)');
      continue;
    end if;

    -- The swallow on its own: reuse an item already made of just that swallow, or make one at the combo price.
    select m.id into v_sw from public.menu_items m
     where (select count(*) from public.menu_item_components c where c.menu_item_id = m.id) = 1
       and exists (select 1 from public.menu_item_components c where c.menu_item_id = m.id and c.recipe_id = r.swallow_id and c.quantity = 1)
     order by m.active desc limit 1;
    if v_sw is null then
      select name into v_name from public.recipes where id = r.swallow_id;
      if exists (select 1 from public.menu_items where lower(name) = lower(v_name)) then v_name := v_name || ' (Swallow)'; end if;
      insert into public.menu_items (name, category, price, counts_as_meal, sort_order, with_soup)
      values (v_name, 'Soup & Swallow', r.price, true, r.sort_order, true) returning id into v_sw;
      insert into public.menu_item_components (menu_item_id, recipe_id, quantity) values (v_sw, r.swallow_id, 1);
      insert into private.menu_changes_12a (what) values ('Added swallow: ' || v_name || ' at N' || to_char(r.price, 'FM999,999,990'));
    elsif not (select with_soup from public.menu_items where id = v_sw) or not (select active from public.menu_items where id = v_sw) then
      update public.menu_items set with_soup = true, active = true, category = 'Soup & Swallow' where id = v_sw returning name into v_name;
      insert into private.menu_changes_12a (what) values ('Now served with soup: ' || v_name);
    end if;

    -- The soup on its own, at N0 unless it already has a price.
    select m.id into v_soup from public.menu_items m
     where (select count(*) from public.menu_item_components c where c.menu_item_id = m.id) = 1
       and exists (select 1 from public.menu_item_components c where c.menu_item_id = m.id and c.recipe_id = r.soup_id and c.quantity = 1)
     order by m.active desc limit 1;
    if v_soup is null then
      select name into v_name from public.recipes where id = r.soup_id;
      if exists (select 1 from public.menu_items where lower(name) = lower(v_name)) then v_name := v_name || ' (Soup)'; end if;
      insert into public.menu_items (name, category, price, counts_as_meal, sort_order, is_soup)
      values (v_name, 'Soup & Swallow', 0, false, r.sort_order + 500, true) returning id into v_soup;
      insert into public.menu_item_components (menu_item_id, recipe_id, quantity) values (v_soup, r.soup_id, 1);
      insert into private.menu_changes_12a (what) values ('Added soup: ' || v_name || ' (free with a swallow)');
    elsif not (select is_soup from public.menu_items where id = v_soup) or not (select active from public.menu_items where id = v_soup) then
      update public.menu_items set is_soup = true, with_soup = false, active = true, counts_as_meal = false where id = v_soup returning name into v_name;
      insert into private.menu_changes_12a (what) values ('Now a soup: ' || v_name);
    end if;

    -- The combo goes.
    if exists (select 1 from public.sale_lines where menu_item_id = r.id) then
      update public.menu_items set active = false where id = r.id;
      insert into private.menu_changes_12a (what) values ('Hidden (has past sales): ' || r.name);
    else
      delete from public.menu_items where id = r.id;
      insert into private.menu_changes_12a (what) values ('Deleted: ' || r.name);
    end if;
  end loop;

  -- 2. Bottled drinks at N400.
  for r in update public.menu_items set price = 400
            where active and price <> 400 and name ~* '(coke|coca|sprite|fanta)' and name !~* '(can|pet|50cl|1 ?l|litre)'
           returning name loop
    insert into private.menu_changes_12a (what) values ('Price N400: ' || r.name);
  end loop;

  -- 3. Egg with Noodles.
  select count(*) into v_n from public.menu_items where active and name ~* '^(boiled |fried )?eggs?$';
  if v_n = 1 and (select count(*) from public.menu_items where active and name ~* 'noodle' and name !~* 'egg') = 1 then
    update public.menu_items e
       set price = 350, companion_id = (select id from public.menu_items where active and name ~* 'noodle' and name !~* 'egg'),
           companion_price = 300, companion_max = 2
     where e.active and e.name ~* '^(boiled |fried )?eggs?$'
       and (e.companion_id is distinct from (select id from public.menu_items where active and name ~* 'noodle' and name !~* 'egg')
            or e.price <> 350 or e.companion_price <> 300)
    returning e.name into v_name;
    if v_name is not null then insert into private.menu_changes_12a (what) values ('Egg set: N350 alone, N300 each (up to 2) with Noodles: ' || v_name); end if;
  else
    insert into private.menu_changes_12a (what) values ('NOT CHANGED: Egg with Noodles (found ' || v_n || ' egg item(s); set it in Menu and Prices > Egg > Cheaper with)');
  end if;
end $$;

commit;

select coalesce((select string_agg(what, E'\n' order by n) from private.menu_changes_12a), 'Nothing to change: already done.') as changes;
