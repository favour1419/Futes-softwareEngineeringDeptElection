# Setup guide (about 2 to 3 hours, on a laptop)

You need `index.html`, `setup.sql`, `voter-access-setup.sql`, and this guide.

## 1. Create the database
1. Go to supabase.com and sign up (free).
2. Click **New project**. Name it `futes-election`. Choose a database password and **write it down**. Pick the region nearest to you.
3. Wait a few minutes until the project finishes setting up.

## 2. Turn off email confirmation
1. In the left menu, open **Authentication**, then **Sign In / Providers** (or **Providers**) and **Email**.
2. Turn **Confirm email** OFF. Save.
   (This is needed because committee members log in with usernames, not real emails.)

## 3. Build the tables
1. Open **SQL Editor**, then **New query**.
2. Open `setup.sql`, copy everything, paste it in, and press **Run**.
3. You should see "Success". If you see a red error, send me the exact message.
   For an existing portal, run the updated `update_voter_details` and `check_voter` function definitions from `setup.sql` in the SQL Editor. The first enables voter corrections after voting opens; the second allows voters to enter their first name and surname without a middle name. Publish the updated `index.html` to apply the matching form text.
4. Run `voter-access-setup.sql` in the SQL Editor to enable committee-managed ballot access codes. It is safe to rerun. It removes the old Gmail-related fields, verification records, and notification records, but does not delete voters, votes, or existing access-code hashes.
5. If you previously deployed the `gmail-code` Edge Function, delete it from **Edge Functions** and remove the `GMAIL_USER` and `GMAIL_APP_PASSWORD` secrets.

## 4. Create the two committee accounts
Do this with the HOD and the governor present, so each types their own password.
1. Open **Authentication**, then **Users**, then **Add user**, then **Create new user**.
2. First account: email `hod-sen@futes-election.com`. The HOD types their own password. Tick **Auto Confirm User**.
3. Second account: email `governor-sen@futes-election.com`. The governor types their own password. Tick **Auto Confirm User**.
4. Open **SQL Editor**, then **New query**, and run the short `insert into admins` block at the bottom of `setup.sql` (remove the `--` at the start of each line first).

Their login usernames are `hod-sen` and `governor-sen`. Passwords can be changed later in the portal under **Committee, Account**.

## 5. Connect the portal
1. In Supabase open **Project Settings**, then **API** (or **Data API**).
2. Copy the **Project URL** and the **anon / public key**.
3. Open `index.html` in any text editor (Notepad is fine). Near the top of the script, replace `PASTE_YOUR_PROJECT_URL_HERE` and `PASTE_YOUR_ANON_KEY_HERE` with those two values. Keep the quote marks. Save.
   Never copy the **service_role** key into the file.

## 6. Put it online (GitHub Pages)
1. Sign up at github.com. Click **New repository**, name it `futes-election`, set it to Public, and create it.
2. Click **Add file, Upload files**, drag in `index.html`, and commit.
3. Open **Settings, Pages**. Under Branch choose `main`, folder `/ (root)`, and Save.
4. After one or two minutes your link appears: `https://YOURNAME.github.io/futes-election`.

## 7. Test (at least 3 days before the election)
1. Open the link. Sign in under **Committee** as `hod-sen`.
2. Add posts, candidates (with photos), the logo, and the voting times. Click **Open voting** in **Election**.
3. Ask 5 to 10 classmates to vote using the practice matric numbers (2501050300 to 2501050376). Ask each person to try voting twice. The second try must be refused.
4. Check **Results** as the committee, and check that students see "not released" until you release it.
5. Check the **Log** tab shows every change.

## 8. Before the real election
1. Close voting. In **Election**, tap **Clear all votes and reset voters**.
2. In **Voters**, tap **Clear voter list**, then paste or upload the real matric numbers and names.
3. In **Access codes**, use **Generate codes for voters without codes** to create unique 6-digit codes for voters who need one. Download the Word-compatible document for voter names, matric numbers, and codes. In **WhatsApp**, enter each voter’s Nigerian number in local format (for example `08012345678`); the portal adds Nigeria’s country code. Open WhatsApp from the voter’s row, review the prefilled message, and press **Send** there. Return to the portal and click **Mark sent** to record it. The status then becomes **WhatsApp sent · click to resend**. Resending creates a new code, invalidates the old one, and opens WhatsApp with the new message. The portal stores only code hashes, so saved codes cannot be viewed later.
4. Check the dates, then tap **Open voting** (or let the opening time do it).
5. After voting closes, release the results.

## If something goes wrong
- **Page says "Loading" for ever:** the two values in step 5 are wrong or missing.
- **Committee login fails:** check the username spelling and that step 4.4 was run.
- **"Not saved" messages:** read the message and send it to me.
- **Need to stop everything:** use the backup Google Form.

## Ballot access codes
No Gmail account, email address, or Edge Function is needed for voter access codes. Codes are 6 digits. Bulk generation skips voters who already have a code; use the individual generate action to replace a lost code. A Word-compatible document can be downloaded with names, matric numbers, and codes generated during the current page session. To send a WhatsApp message, save a Nigerian number in local format (for example `08012345678`) in the **WhatsApp** tab. After pressing **Send** in WhatsApp, confirm it in the portal with **Mark sent**. The sent tag can be clicked to resend; resending creates a new code and invalidates the old one. Previously saved codes cannot be recovered because only hashes are stored. To reset a committee password, use the Supabase dashboard.
