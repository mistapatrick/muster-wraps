-- =====================================================================
-- Update 7 (28 Nov 2026): a full Activity Log for the owner and the Super Admin
-- For a Supabase project set up before this date. Run 04 to 09 first if you have not already.
-- Run it once in the Supabase SQL Editor. Running it a second time does no harm.
--
-- Adds to the log: each person's role, sign-ins and sign-outs, and food or drinks posted to the till.
-- Older entries get the role the person has now.
-- =====================================================================
begin;

alter table public.audit_log add column if not exists actor_role text;
create index if not exists audit_log_user_at on public.audit_log (user_id, at desc);
update public.audit_log a set actor_role = p.role::text from public.profiles p where p.id = a.user_id and a.actor_role is null;

create or replace function private.audit() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_row jsonb; v_old jsonb;
begin
  if tg_op = 'DELETE' then v_row := to_jsonb(old); else v_row := to_jsonb(new); end if;
  if tg_op = 'UPDATE' then
    select jsonb_object_agg(n.key, jsonb_build_object('from', o.value, 'to', n.value)) into v_old
    from jsonb_each(to_jsonb(new)) n join jsonb_each(to_jsonb(old)) o on o.key = n.key
    where n.value is distinct from o.value and n.key not in ('stock_qty','avg_cost','ready_qty');
    if v_old is null then return new; end if;
  end if;
  insert into public.audit_log (user_id, actor_role, action, entity, entity_id, details)
  values (auth.uid(), public.my_role()::text, lower(tg_op), tg_table_name, v_row->>'id',
          case tg_op when 'UPDATE' then v_old else v_row - 'stock_qty' - 'avg_cost' - 'ready_qty' end);
  return coalesce(new, old);
end $$;

create or replace trigger audit_prepared_added after insert on public.prepared_movements
  for each row when (new.type in ('produce','write_off','count')) execute function private.audit();

create or replace function public.log_event(p_action text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return; end if;
  if p_action not in ('sign_in','sign_out','idle_sign_out') then raise exception 'Unknown event'; end if;
  insert into public.audit_log (user_id, actor_role, action, entity) values (auth.uid(), public.my_role()::text, p_action, 'session');
end $$;

create or replace function public.audit_summary(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(to_jsonb(x) order by x.actions desc) from (
    select a.user_id, coalesce(p.full_name, 'Database (no login)') as name, coalesce(p.role::text, max(a.actor_role)) as role,
           count(*) as actions, max(a.at) as last_at,
           max(a.at) filter (where a.action = 'sign_in') as last_sign_in
      from public.audit_log a left join public.profiles p on p.id = a.user_id
     where a.at >= (p_from::timestamp at time zone 'Africa/Lagos') and a.at < ((p_to + 1)::timestamp at time zone 'Africa/Lagos')
     group by a.user_id, p.full_name, p.role) x), '[]'::jsonb);
end $$;

revoke execute on all functions in schema public from anon, public;
revoke execute on all functions in schema private from anon, authenticated, public;
grant execute on all functions in schema public to authenticated;

commit;

select 'Update 7 installed: Activity Log' as result;
