gh-- ============================================================
-- LATER, after you create the two committee accounts (see SETUP-GUIDE, step 4),
-- run this in a NEW query to make them committee members:
--
-- insert into admins (user_id)
-- select id from auth.users
-- where email in ('hod-sen@futes-election.com', 'governor-sen@futes-election.com');
-- ============================================================
