-- Makes your first login the Super Admin.
-- 1. Create the login first: Supabase > Authentication > Users > Add user.
-- 2. Replace PUT-YOUR-EMAIL-HERE below with that login's email (keep the quotation marks).
-- 3. Click Run. You should see one row: Developer | super_admin | true

update public.profiles
   set role = 'super_admin', active = true, full_name = 'Developer'
 where id = (select id from auth.users where lower(email) = lower('anekwepatrick@gmail.com'))
returning full_name, role, active;
