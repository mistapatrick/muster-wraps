-- =====================================================================
-- 13a (12 Dec 2026): set up every swallow and every soup by name. Run AFTER 13_update_more_soups.sql.
-- Run it once in the Supabase SQL Editor. Running it again does no harm. The list at the end shows what it did.
--
--  Swallows (served with soup of the customer's choice): Semo, Garri (Eba), Akpu (Fufu), Pounded Yam, Wheat
--  Soups (free with a swallow, posted to the till by the kitchen or Data Entry): Egusi, Vegetable, Ogbono, Ora, Bitterleaf
--
--  For each one it uses the menu item that is already there, or makes one from the kitchen recipe of the same name.
--  Any "Swallow + Soup" item still on the menu is deleted (never sold) or hidden (has past sales).
--  If there is no menu item and no recipe (for example Wheat), the list tells you to add it.
-- =====================================================================
do $$ begin
  if not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'menu_items' and column_name = 'with_soup') then
    raise exception 'Run 12_update_till_options.sql and 13_update_more_soups.sql first, then run this file again. Nothing was changed.';
  end if;
end $$;

create table if not exists private.menu_changes_13a (n serial, what text);
truncate private.menu_changes_13a;

do $$
declare
  swallows text[][] := array[
    ['Semo',        '\msemo'],
    ['Garri (Eba)', '\m(garri|eba)\M'],
    ['Akpu (Fufu)', '\m(akpu|fufu)\M'],
    ['Pounded Yam', '\m(pounded|poundo)'],
    ['Wheat',       '\mwheat\M']];
  soups text[][] := array[
    ['Egusi Soup',      '\megusi'],
    ['Vegetable Soup',  '\mvegetable\s*soup|^\s*vegetable\s*$'],
    ['Ogbono Soup',     '\mogbono'],
    ['Ora Soup',        '\m(ora|oha)\M'],
    ['Bitterleaf Soup', '\mbitter\s*-?\s*leaf']];
  any_soup text := '\megusi|\mvegetable\s*soup|\mogbono|\m(ora|oha)\M|\mbitter\s*-?\s*leaf|\msoup\M';
  any_swallow text := '\msemo|\m(garri|eba|akpu|fufu|wheat)\M|\m(pounded|poundo)';
  i int; v_label text; v_pat text; v_rec uuid; v_rname text; v_price numeric; v_id uuid; v_n int; r record;
begin
  -- 1. Swallows
  for i in 1 .. array_length(swallows, 1) loop
    v_label := swallows[i][1]; v_pat := swallows[i][2];
    with u as (
      update public.menu_items m set with_soup = true, is_soup = false, category = 'Soup & Swallow'
       where m.active and m.name !~ '\+' and m.name ~* v_pat and m.name !~* any_soup and not m.with_soup
      returning m.name)
    select count(*) into v_n from u;
    if v_n > 0 then
      insert into private.menu_changes_13a (what) values ('Swallow, served with soup: ' || v_label);
    elsif exists (select 1 from public.menu_items m where m.with_soup and m.name ~* v_pat and m.name !~ '\+') then
      null; -- already set up
    else
      select id, name into v_rec, v_rname from public.recipes
       where active and name ~* v_pat and name !~* any_soup order by length(name) limit 1;
      if v_rec is null then
        insert into private.menu_changes_13a (what) values ('NOT FOUND: ' || v_label || '. Add it in Menu and Prices > + Quick add (Made in the kitchen), then open it and choose "This is a swallow".');
        continue;
      end if;
      select max(price) into v_price from public.menu_items where name ~ '\+' and name ~* v_pat;
      if exists (select 1 from public.menu_items where lower(name) = lower(v_rname)) then v_rname := v_rname || ' (Swallow)'; end if;
      -- With no price to copy it stays off the menu until the owner sets one, so it is never sold for N0.
      insert into public.menu_items (name, category, price, counts_as_meal, sort_order, with_soup, active)
      values (v_rname, 'Soup & Swallow', coalesce(v_price, 0), true, 40 + i, true, v_price is not null) returning id into v_id;
      insert into public.menu_item_components (menu_item_id, recipe_id, quantity) values (v_id, v_rec, 1);
      insert into private.menu_changes_13a (what) values ('Added swallow: ' || v_rname ||
        case when v_price is null then ' (off the menu: set its price in Menu and Prices and switch it on)' else ' at N' || to_char(v_price, 'FM999,999,990') end);
    end if;
  end loop;

  -- 2. Soups
  for i in 1 .. array_length(soups, 1) loop
    v_label := soups[i][1]; v_pat := soups[i][2];
    with u as (
      update public.menu_items m set is_soup = true, with_soup = false, counts_as_meal = false, category = 'Soup & Swallow'
       where m.active and m.name !~ '\+' and m.name ~* v_pat and m.name !~* any_swallow and not m.is_soup
      returning m.name)
    select count(*) into v_n from u;
    if v_n > 0 then
      insert into private.menu_changes_13a (what) values ('Soup, free with a swallow: ' || v_label);
    elsif exists (select 1 from public.menu_items m where m.active and m.is_soup and m.name ~* v_pat) then
      null; -- already set up
    else
      select id, name into v_rec, v_rname from public.recipes
       where active and name ~* v_pat and name !~* any_swallow order by length(name) limit 1;
      if v_rec is null then
        insert into private.menu_changes_13a (what) values ('NOT FOUND: ' || v_label || ' has no recipe. Add the recipe in Recipes, then add a menu item for it and choose "This is a soup".');
        continue;
      end if;
      if exists (select 1 from public.menu_items where lower(name) = lower(v_rname)) then v_rname := v_rname || ' (Soup)'; end if;
      insert into public.menu_items (name, category, price, counts_as_meal, sort_order, is_soup)
      values (v_rname, 'Soup & Swallow', 0, false, 60 + i, true) returning id into v_id;
      insert into public.menu_item_components (menu_item_id, recipe_id, quantity) values (v_id, v_rec, 1);
      insert into private.menu_changes_13a (what) values ('Added soup: ' || v_rname || ' (free with a swallow)');
    end if;
  end loop;

  -- 3. Swallow and soup items that must be linked to a kitchen recipe, or the kitchen cannot post them
  for r in select m.name from public.menu_items m
            where m.active and (m.with_soup or m.is_soup)
              and not exists (select 1 from public.menu_item_components c where c.menu_item_id = m.id and c.recipe_id is not null)
  loop
    insert into private.menu_changes_13a (what) values ('CHECK: ' || r.name || ' is not linked to a recipe. Open it in Menu and Prices > Made from and add its recipe.');
  end loop;

  -- 4. Old "Swallow + Soup" items
  for r in select m.id, m.name from public.menu_items m
            where m.active and not m.with_soup and not m.is_soup
              and (m.name ~ '\+' or m.name ~* '\mand\M|/|&') and m.name ~* any_swallow and m.name ~* any_soup
  loop
    if exists (select 1 from public.sale_lines where menu_item_id = r.id) then
      update public.menu_items set active = false where id = r.id;
      insert into private.menu_changes_13a (what) values ('Hidden (has past sales): ' || r.name);
    else
      delete from public.menu_items where id = r.id;
      insert into private.menu_changes_13a (what) values ('Deleted: ' || r.name);
    end if;
  end loop;
end $$;

-- What the till now has, then what this run changed
select coalesce((select string_agg(what, E'\n' order by n) from private.menu_changes_13a), 'Nothing to change: already done.')
       || E'\n\nSwallows now: ' || coalesce((select string_agg(name || ' N' || to_char(price, 'FM999,999,990'), ', ' order by sort_order, name) from public.menu_items where active and with_soup), 'none')
       || E'\nSoups now: ' || coalesce((select string_agg(name, ', ' order by sort_order, name) from public.menu_items where active and is_soup), 'none') as changes;
