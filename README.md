# Muster Wraps Business App: Installation Guide

The whole setup is done in your web browser, on three websites. You do not install or run anything on the
laptop, and you do not need the Terminal.

| Website | What it does for the app | Cost |
| --- | --- | --- |
| **Supabase** | The database: stores sales, stock, staff, prices and logins | Free plan |
| **GitHub** | Holds the app's code | Free |
| **Vercel** | Runs the app on the internet and gives it a web address | Free plan |

When you finish, the app lives at a web address such as `https://muster-wraps-app.vercel.app`. Staff open that
address in Chrome on their phones and sign in. That is all they ever do.

## Before you start

- **Time:** about 45 minutes.
- **You need:** the file `muster-wraps-app.zip`, a GitHub account (create one at <https://github.com/signup> if
  needed), and a notebook or password manager for passwords.
- **There is no `index.html`, and that is normal.** The files in the zip are the app's source code. Vercel
  turns them into the working app. You never open them yourself.
- **Button names:** Supabase, GitHub and Vercel rename buttons from time to time. If a name here differs
  slightly from what you see, choose the closest match.

**First, unzip the file.** Open the **Files** app, go to **Downloads**, right-click `muster-wraps-app.zip` and
choose **Extract** (or **Extract Here**). A folder named `muster-wraps-app` appears. Leave it there.

---

## Part A. Supabase: create the database (15 minutes)

### A1. Create an account and a project

1. Go to <https://supabase.com> and click **Start your project**. Sign in with your GitHub account.
2. Click **New project**.
3. **Name:** type `muster-wraps`.
4. **Database password:** click **Generate a password**, copy it, and save it in your notebook.
5. **Region:** choose the one closest to Nigeria in the list (a Europe or Africa region).
6. Click **Create new project** and wait about two minutes until the project page opens.

### A2. Build the tables (file 1 of 2)

1. In the **Files** app, open **Downloads > muster-wraps-app > supabase**.
2. Right-click **01_schema.sql** and choose **Open With > Text Editor**.
3. Press **Ctrl+A** (select all), then **Ctrl+C** (copy). Close the Text Editor.
4. In Supabase, click **SQL Editor** in the left menu. An empty query box opens.
5. Click inside the box and press **Ctrl+V** to paste.
6. Click the green **Run** button.

**You should see:** `Success. No rows returned`.
**If Supabase shows a warning** and asks you to confirm, choose to run the query. The file is safe.
**If you see a red error**, stop. Delete the project (Project Settings > General > Delete project) and start
A1 again, making sure you copy the whole file.

### A3. Load the menu and prices (file 2 of 2)

Click the **+** in the SQL Editor to open a **new** empty query box. Then repeat A2 with the file **02_seed.sql**.

**You should see:** `Success. No rows returned`.

Run each file **once only**.

### A4. Check the data arrived

Click **Table Editor** in the left menu, then click **menu_items**.

**You should see:** 25 rows, including Jollof Rice with a price of 1000.

### A5. Stop strangers from creating accounts

1. Click **Authentication** in the left menu, then **Sign In / Providers**.
2. Switch **Allow new users to sign up** to **off**.
3. Click **Save changes**.

### A6. Find your three keys

Click **Project Settings** (the gear icon), then **API Keys**. Leave this tab open. You will copy three
values from it in Part C.

| Value | Where it is |
| --- | --- |
| **Project URL** | Click the **Connect** button at the top of the page. Looks like `https://abcdefgh.supabase.co` |
| **Publishable key** | On the API Keys page. Starts with `sb_publishable_` |
| **Secret key** | On the API Keys page. Starts with `sb_secret_`. Use its copy button |

If the page shows "anon" and "service_role" keys instead, those work too: anon is the publishable key and
service_role is the secret key.

**The secret key opens the whole database. Never send it to anyone or post it anywhere.**

---

## Part B. GitHub: upload the code (10 minutes)

### B1. Create an empty private repository

1. Go to <https://github.com> and sign in.
2. Click the **+** at the top right, then **New repository**.
3. **Repository name:** type `muster-wraps-app`.
4. Choose **Private**.
5. Leave everything else as it is. Do **not** tick "Add a README file".
6. Click **Create repository**.

### B2. Upload the files

1. On the page that opens, find the line "Get started by creating a new file or **uploading an existing file**" and click **uploading an existing file**.
2. In the **Files** app, open **Downloads > muster-wraps-app**. You should see `package.json`, `README.md` and the folders `public`, `scripts`, `src` and `supabase`. If you see only another folder named `muster-wraps-app`, open that one.
3. Press **Ctrl+A** to select everything in that folder.
4. Drag the selection into the browser, onto the box that says "Drag files here".
5. Wait until the files are listed under the box (about 55 files).
6. Scroll down and click the green **Commit changes** button.

**You should see:** the repository page listing `public`, `scripts`, `src`, `supabase` and `package.json`.

**Check this:** `package.json` must be in that first list. If the list shows only one folder named
`muster-wraps-app`, you dragged the folder itself instead of its contents. See "If something goes wrong".

---

## Part C. Vercel: put the app online (10 minutes)

### C1. Create a Vercel account

Go to <https://vercel.com/signup>, choose **Hobby**, and click **Continue with GitHub**.

### C2. Import the code

1. Click **Add New...** then **Project**.
2. Find **muster-wraps-app** in the list and click **Import**. If it is not listed, click **Adjust GitHub App Permissions** and allow Vercel to see the repository.

### C3. Give Vercel the three keys

Open the **Environment Variables** section. Add three entries. For each one, type the **Key** exactly as
shown, paste the **Value** from the Supabase tab (A6), and click **Add**.

| Key (type exactly) | Value (paste from Supabase) |
| --- | --- |
| `NEXT_PUBLIC_SUPABASE_URL` | Project URL |
| `NEXT_PUBLIC_SUPABASE_ANON_KEY` | Publishable key |
| `SUPABASE_SERVICE_ROLE_KEY` | Secret key |

### C4. Deploy

Click **Deploy** and wait one to three minutes.

**You should see:** a "Congratulations" page with a picture of the Muster Wraps login screen. Click
**Continue to Dashboard**. Your app's address is under **Domains**, for example
`https://muster-wraps-app.vercel.app`. Write it down. This is the address staff will use.

### C5. Tell Supabase the app's address

1. In Supabase click **Authentication**, then **URL Configuration**.
2. In **Site URL**, paste your Vercel address and click **Save changes**.

---

## Part D. Create the logins (10 minutes)

### D1. Create your own login in Supabase

1. In Supabase click **Authentication**, then **Users**.
2. Click **Add user**, then **Create new user**.
3. Type your email address and a password of at least 10 characters. Write the password down.
4. Leave **Auto Confirm User** ticked.
5. Click **Create user**.

### D2. Make that login the Super Admin

1. Click **SQL Editor**, then the **+** for a new empty query box.
2. Copy the grey box below and paste it in.
3. Replace `PUT-YOUR-EMAIL-HERE` with the email from D1. Keep the quotation marks around it.
4. Click **Run**.

```sql
update public.profiles
   set role = 'super_admin', active = true, full_name = 'Developer'
 where id = (select id from auth.users where lower(email) = lower('PUT-YOUR-EMAIL-HERE'))
returning full_name, role, active;
```

**You should see:** one row reading `Developer`, `super_admin`, `true`.
**If you see** "No rows returned", the email does not match the one in D1. Correct it and click Run again.

### D3. Sign in to the app

Open your Vercel address (C4) in the browser and sign in with the email and password from D1.

**You should see:** the Muster Wraps dashboard.

### D4. Create the other logins inside the app

1. Tap **More**, then **User Accounts**, then **+ Add**.
2. Fill in the name, an email, a password of at least 10 characters, and the role. The email is only a username; nothing is sent to it.
3. Tap **Create account**.

Do this for each person:

| Role to choose | For |
| --- | --- |
| Admin | Mrs Jessica Yahaya |
| Cashier | The person recording sales |
| Storekeeper | The person managing the store |
| Data Entry | The person entering menu, prices and expenses (can also post food to the till) |
| Store + Data Entry | Only if one person does both the store and data entry |
| Kitchen | Each cook who records the food prepared and confirms what the store issues |

Write down each email and password and hand them over privately.

---

## Part E. First walk-through (15 minutes)

Use the Vercel address on a phone or the laptop. Sign in as each account, in this order:

| Sign in as | Do this |
| --- | --- |
| Admin | More > Opening Balances and Capital. Enter cash at hand, bank balance, equipment and opening stock |
| Data Entry | Entry > Raw Material Prices. Correct any price marked "Estimate" |
| Storekeeper | Receive some goods, then Issue to Kitchen |
| Kitchen | From Store: tap **All received** on the issue. Food Ready: tap **+ Cooked** on two or three items and enter how many |
| Data Entry | Debtors: add one test customer with a small credit limit |
| Cashier | Open Shift (count the cash in the till), tap menu items (see how many are left), complete a sale, sell one item on Credit to the test customer, then Close Shift |
| Admin | Look at the Dashboard and Reports |

This walk-through is the first real test of the app against Supabase. If anything fails, note the screen you
were on and the exact message shown.

---

## Part F. Phones, printer and updates

### F1. Put the app icon on each phone

On each Android phone: open the Vercel address in Chrome, tap the **three dots** at the top right, tap
**Add to Home screen**, then **Install**. The app now opens full screen from a Muster Wraps icon.

### F2. Receipt printer (80mm)

- **Bluetooth printer with an Android phone:** install the printer maker's print service app from the Play Store, pair the printer in the phone's Bluetooth settings, then tap **Print** on a receipt and choose the printer.
- **USB printer with a laptop:** install the printer's driver, choose 80mm paper, and set Margins to **None** in the print window.
- **No printer yet:** tap **Share** on the receipt to send it by WhatsApp.

### F3. Installing an update

An update can have two parts: a database script (a file in `supabase` starting with `04_`, `05_` and so on) and
changed app files. Do it outside opening hours, and do both parts one straight after the other.

1. **Database first.** In Supabase open **SQL Editor**, click **+** for a new query box, paste the whole of the
   new script (for example `04_update_shift_opening.sql`) and click **Run**. You should see a line ending in
   "installed". Run each update script once.
2. **Then the app files.** Unzip the new zip. On GitHub open the repository, click **Add file > Upload files**,
   open the unzipped `muster-wraps-app` folder, press **Ctrl+A**, drag everything onto the upload box, and click
   **Commit changes**. Files with the same name are replaced; nothing else is touched.
3. Wait about two minutes for Vercel to put the new version online, then reload the app on each phone.

A **new** Supabase project set up from the latest `01_schema.sql` already includes every update. Skip the
`04_` and later scripts in that case.

### Update history

| Date | Script to run | What changed |
| --- | --- | --- |
| 16 Nov 2026 | `04_update_shift_opening.sql` | Cashiers open a shift by counting the float; handover check between cashiers; admin can close a forgotten shift; "Powered by Business Labs" support line |
| 17 Nov 2026 | `05_update_safe_retries.sql` | Safe retries: a sale, delivery, issue, shift, expense, advance or capital entry is never recorded twice when a reply is lost and the user taps again |
| 27 Nov 2026 | `06_update_kitchen_credit.sql` | Kitchen role; food prepared and counted down at the till; the till can be limited to what the kitchen prepared and drinks in stock; kitchen confirms store issues; multi-buy offers (2 for ₦500); credit sales to approved debtors with limits; debtors book with repayments, days running and days to clear; Kitchen and Stock Report; command to delete test data |
| 27 Nov 2026 | `07_update_delete_items.sql` | Delete button on menu items, recipes and raw materials (admin, super admin, data entry). Anything with past sales, stock or kitchen records is hidden instead, so reports stay correct |
| 27 Nov 2026 | `08_update_counter_only.sql` | The till always sells only what the kitchen has handed over (food and drinks), never below zero, no switch. Menu items not linked to food or a drink cannot be sold. Admin, super admin and data entry can view, remove a mistaken entry, reset to zero or delete on the kitchen screen. Any negative balance is set to zero |
| 28 Nov 2026 | `09_update_roles_payroll.sql` | New role Store + Data Entry (Data Entry and Storekeeper stay separate); only the owner resets, corrects or writes off (staff, waste, charity) what is at the till; payroll deductions for infractions, damages and other, taken automatically with the balance worked out |
| 28 Nov 2026 | `10_update_activity_log.sql` | Activity Log for the owner and Super Admin: every action with the person's role, sign-ins and sign-outs, food and drinks posted to the till; filter by period, person, role and area; summary per person; download |
| 28 Nov 2026 | `11_update_all_spending.sql` | Expenses screen records all spending: food stuff, ingredients, packaging and drinks for resale (into the store), production costs not kept in stock (counted in cost of sales), and running costs; All spending report by group and category |
| 12 Dec 2026 | `12_update_till_options.sql` | Swallow sold on its own with one soup, or two mixed half and half, free (soup taken from the kitchen count, its cost added to the swallow); half plates; staff prices; money off a sale with a reason (cashier limit set by the owner); cheaper with another item (Egg with Noodles); Quick add for new items to sell |
| 12 Dec 2026 | `12a_menu_changes.sql` (optional, after 12) | Replaces the "Swallow + Soup" combo items with separate swallows and soups; bottled Coke, Sprite and Fanta at ₦400; Egg ₦350, or ₦300 (up to 2) with Noodles. Lists what it changed |

| 12 Dec 2026 | `13_update_more_soups.sql` | A swallow can take any number of soups up to five, shared equally (two = half each, three = a third each) |
| 12 Dec 2026 | `13a_swallows_and_soups.sql` (after 13) | Sets up every swallow (Semo, Garri, Akpu, Pounded Yam, Wheat) and soup (Egusi, Vegetable, Ogbono, Ora, Bitterleaf) by name and removes any remaining "Swallow + Soup" items. Lists what it did and what is missing |

| 14 Dec 2026 | `14_update_sale_fix.sql` | Fixes "UPDATE requires a WHERE clause" on Complete Sale (Supabase refuses a database change without a WHERE condition) |

| 14 Dec 2026 | `15_update_payroll.sql` | Daily attendance at Close Shift with transport paid from the till; free staff meals (up to ₦1,300 a day at menu prices); PAYE, pension, NHF and NHIS set per staff member (nothing taken until entered); late coming and other punishments as deductions; salaries paid by cash, transfer or cheque, in parts, with post-dated cheques cleared, bounced or cancelled; payments to government. Pay runs approved earlier are recorded as paid in full on their pay date, so the books do not change |

Run the update scripts **in order** (04 to 12, 12a, 13, 13a, 14, then 15). If you ever run 04 again, run 05 to 15 again straight after it.

**After installing 12 and 12a:** read the table 12a shows. Anything marked NOT CHANGED is set by hand in Data Entry > Menu and Prices. Delete the old separate "(Half Plate)" items there too: half plates are now a size of the full item.

**After installing 09:** Data Entry no longer does store work. If your Data Entry person also runs the store, change their role to **Store + Data Entry** in More > User Accounts.

**After installing 08:** drinks and water reach the till the same way as food. The storekeeper issues them to the kitchen (**Stock > Issue**), and the kitchen records what it hands to the cashier on the **Food Ready** screen. Any menu item listed in red at the top of that screen ("Menu items the till cannot sell") needs **Made from** set in **Menu and Prices**, or deleting.

**After installing 06:** the till limit starts **off**, so selling carries on as before. Once the kitchen has entered
the day's food on the **Food Ready** screen, the admin switches it on in **Data Entry > Business Info > Kitchen and
till**. Set the beef offer in **Data Entry > Menu and Prices > Beef**: price 300, offer 2 for 500.

### F3b. Deleting test data before the restaurant goes live

When testing is finished and you want to start clean, without losing the menu, recipes, prices, logins or staff:

1. Open the file `supabase/90_delete_test_data.sql` in the zip and read the top. It lists exactly what is kept and what is deleted.
2. In Supabase open **SQL Editor**, click **+**, and paste the whole file.
3. On the last line replace `TYPE THE WORDS HERE` with `DELETE ALL TEST DATA` (capitals, keep the quotes).
4. Click **Run**. **You should see:** "Test data deleted. The next receipt will be MW-000001."

This cannot be undone. If the words are not exactly right, nothing is deleted. Then enter the real opening stock
and opening balances (More > Opening Balances and Capital) before the first real sale.

### F4. Keeping the data safe

- The free Supabase plan keeps no automatic backups, and it pauses a project after a week with no activity. Daily use prevents the pause.
- A weekly backup needs a developer and one Terminal command. It is described in the developer notes at the end.
- As far as I know, Vercel intends the Hobby plan for personal, non-commercial use. It is fine for testing. Read Vercel's current terms before the restaurant depends on it every day.

---

## If something goes wrong

| What you see | What it means | What to do |
| --- | --- | --- |
| Red error when running `01_schema.sql` | The file was not copied whole, or was run twice | Delete the Supabase project and redo Part A |
| Cashier sees "Open your shift first" | The shift has not been opened today | Tap **Shift**, count the till, tap **Open Shift** |
| After an update, opening a shift fails with "function ... does not exist" | The database script for the update was not run | Run the `04_` script in the Supabase SQL Editor (F3, step 1) |
| After an update, selling or saving fails with "function ... does not exist" or "could not find the function" | An update script was not run | Run `05_update_safe_retries.sql` then `06_update_kitchen_credit.sql` in the Supabase SQL Editor |
| Cashier sees "Not enough ... ready" or an item shows **Finished** | The kitchen has not recorded that food or drink, or it is sold out | Kitchen: Food Ready > **+ Cooked** (food) or **+ Handed to cashier** (drinks) |
| An item shows **Not set up** on the Sell screen | The menu item is not linked to any food or drink | Menu and Prices > the item > **Made from**: add the recipe or drink |
| Tapping Delete says the item "is used by" something | A recipe or material is still part of a menu item or another recipe | Remove it from those first, as the message says, then delete again |
| After an update, Delete fails with "could not find the function" | Update 4 was not run | Run `07_update_delete_items.sql` in the Supabase SQL Editor |
| Credit sale refused: "can only take ... more on credit" | The customer has reached their limit | Take payment another way, or the admin raises the limit under Debtors > Edit |
| GitHub shows only one folder named `muster-wraps-app` | The folder was dragged instead of its contents | In Vercel, during C2, click **Edit** next to **Root Directory** and choose `muster-wraps-app`. Or delete the repository and redo Part B |
| Vercel says "No Next.js version detected" or the build fails | Same cause as the row above | Same fix |
| The login page says the app is not connected | The three keys are missing or misspelled in Vercel | Vercel > your project > Settings > Environment Variables. Correct them, then Deployments > three dots > Redeploy |
| "Wrong email or password" | Typing mistake | Check the email and password. A Super Admin can reset passwords under More > User Accounts |
| "Your account is not active yet" | Step D2 was skipped or the email did not match | Redo D2 |
| User Accounts page will not load, or creating an account fails | The secret key is missing or wrong in Vercel | Fix `SUPABASE_SERVICE_ROLE_KEY` as in the fourth row |
| "You do not have permission" | That role is not allowed in that area | Nothing. The database is doing its job |
| Signed out unexpectedly | 15 minutes without activity (every role except Cashier) | Sign in again |
| Receipt prints on a full page | Wrong paper size | Choose the 80mm printer and set Margins to None |

---

## Developer notes (optional)

Nothing in this section is needed to install or use the app.

**Stack:** Next.js 15 (App Router), TypeScript, Tailwind CSS 4, Supabase (Postgres and Auth).

**Roles:** Super Admin, Admin, Cashier, Storekeeper, Data Entry (records and kitchen posting), Store + Data Entry (both jobs, for when one person covers them), Kitchen.
All but the Cashier are signed out after 15 minutes idle.

| Area | Where |
| --- | --- |
| Tables, security rules, business functions | `supabase/01_schema.sql` |
| Starting data from the spreadsheets | `supabase/02_seed.sql` |
| First Super Admin (step D2) | `supabase/03_first_admin.sql` |
| Update 1: shift opening and handover, for databases set up before 16 Nov 2026 | `supabase/04_update_shift_opening.sql` (frozen as shipped) |
| Update 2: safe retries, for databases set up before 17 Nov 2026 | `supabase/05_update_safe_retries.sql` (generated from `01_schema.sql`) |
| Update 3: kitchen, availability, offers, credit and debtors, for databases set up before 27 Nov 2026 | `supabase/06_update_kitchen_credit.sql` (frozen as shipped) |
| Update 4: deleting menu items, recipes and raw materials | `supabase/07_update_delete_items.sql` (frozen as shipped) |
| Update 5: the till sells only what the kitchen handed over | `supabase/08_update_counter_only.sql` (frozen as shipped) |
| Update 6: Store + Data Entry role, owner-only kitchen corrections, payroll deductions | `supabase/09_update_roles_payroll.sql` (frozen as shipped) |
| Update 7: Activity Log | `supabase/10_update_activity_log.sql` (frozen as shipped) |
| Update 8: all spending on the Expenses screen | `supabase/11_update_all_spending.sql` (frozen as shipped) |
| Update 9: soup and swallow, half plates, discounts, staff and companion prices, quick add | `supabase/12_update_till_options.sql` (frozen as shipped) |
| Update 10: up to five soups on one swallow | `supabase/13_update_more_soups.sql` (frozen as shipped) |
| Update 11: Complete Sale fix | `supabase/14_update_sale_fix.sql` (frozen as shipped) |
| Update 12: payroll (attendance, transport, staff meals, statutory deductions, salary payments and cheques) | `supabase/15_update_payroll.sql` (built from `01_schema.sql`) |
| Menu changes of 12 Dec 2026 (optional) | `supabase/12a_menu_changes.sql` |
| Swallows and soups set up by name | `supabase/13a_swallows_and_soups.sql` |
| Delete test data, keep setup | `supabase/90_delete_test_data.sql` calls `private.delete_test_data()`, which the app cannot reach |
| Safe-retry references in the app | `src/lib/ref.ts` |
| Support line text and number | `src/lib/brand.ts` |
| Database checks used in development | `supabase/tests/` (plain Postgres only, never on Supabase) |
| Session refresh, login redirect, idle timeout, Content-Security-Policy | `src/middleware.ts` |
| Roles and navigation | `src/lib/roles.ts` |
| Input validation shared by all forms | `src/lib/schemas.ts` |
| Screens | `src/app/(app)/...` |
| Creating logins, resetting passwords (server only) | `src/app/api/admin/users/route.ts` |

**Running it on a laptop (for development only).** Needs Node.js 20.9 or newer.

```bash
npm install
npm run setup          # asks for the three Supabase values and writes .env.local
npm run create-users   # optional: creates the six logins from the Terminal
npm run dev            # http://localhost:3000
```

**Weekly backup.** In Supabase click Connect, copy the Session pooler connection string, insert the database
password, then:

```bash
pg_dump "CONNECTION-STRING" --schema=public --no-owner -Fc -f muster-backup-$(date +%F).dump
```

**Key rules, all enforced in the database**

- Cost per unit = (ingredients at current prices + gas + fixed lines + sub-recipes) divided by batch yield.
- Sales are created only by `create_sale`, which reads prices and offers from the database, stores the unit cost at the time of sale, counts down the kitchen's prepared portions and resale stock, and (when the till limit is on) refuses to sell more than is available. A credit sale needs an active debtor and never takes them past their limit.
- Prepared food is a count of portions per recipe (`prepared_movements`). Its ingredients were already costed when the store issued them, so it is not valued again. Older portions are found first in, first out against the recipe's "keeps for" days.
- Debtor balances are always worked out from credit sales minus repayments. Repayments clear the oldest credit first, which gives days running and days to clear. Cash repayments taken during a shift are added to that shift's expected cash. Credit sales count as sales on the income statement and as debtors on the statement of financial position.
- Stock changes only through `receive_stock`, `issue_stock` and `count_stock`, valued at weighted average cost.
- Statements are calculated from the source records. Recipe costs are a pricing guide and never enter the accounts.
- The audit log is written by triggers.

**Security review (17 Nov 2026)**

| Area | Finding | Status |
| --- | --- | --- |
| SQL injection | No SQL is built from user input. The app talks to the database only through the Supabase client (parameterised) and typed database functions. The one dynamic statement is an install-time loop over table names quoted with `%I`. Every `security definer` function fixes its `search_path` | No issue |
| HTML and script injection | Nothing renders raw HTML; React escapes all text; redirects go to fixed paths only; the Content-Security-Policy allows only scripts carrying a per-request nonce. Tested in Chrome with HTML and script planted in a menu name and the receipt footer: shown as plain text, nothing ran | No issue |
| Idempotency: lost replies | A sale or stock delivery retried after a lost reply was recorded twice (reproduced) | Fixed: request references (`request_log`, `src/lib/ref.ts`) on sales, receive, issue, opening stock, open and close shift, admin close, expenses, advances and capital entries |
| Idempotency: repeated decisions | Approving a void, a void request or a pay run a second time raised an error | Fixed: a repeat is accepted quietly and changes nothing |
| Idempotency: setup scripts | `01_schema.sql` could stop half-way and leave a broken database | Fixed: it now runs as one transaction. `02` was already one transaction. `03`, `04` and `05` are safe to run twice |
| Remaining, low | Retrying a new menu item, material, recipe or staff record after a lost reply shows "That name already exists" (the first save did work); a retried recipe line can appear twice and is removed with its ✕ | Accepted |
| Update 3 (27 Nov 2026) | Kitchen role sees no prices or costs; ready portions and debtor balances cannot be typed in, only changed by guarded functions; credit limit checked inside the sale with the debtor row locked; recording food, write-offs, repayments and new debtors use the same safe-retry references; the kitchen cannot confirm an issue it made itself; the delete-test-data function is in the private schema, unreachable from the app, and needs an exact phrase | Tested |
| Remaining, low | Text fields refuse `<` and `>` in the browser only. This is extra; the real protection is React's escaping. Any future export (CSV, email) must escape text too | Accepted |

**Tested:** the database on PostgreSQL 16 as each of the six roles (156 checks), on a fresh install and on an old install upgraded with 04 to 11 (06 to 11 run twice); a clean install and production build
from the zip; every screen opened in Chrome at phone and desktop size against recorded data.
**Not yet tested:** the app against a live Supabase project, and the click-by-click steps on the Supabase,
GitHub and Vercel websites. Part E is that test.

**Not built yet:** two-step login for admins; scheduled automatic backups; offline queueing of sales;
supplier credit; writing off a bad debt; PAYE and pension; depreciation of equipment.
