-- THROWAWAY, never merge: proves CI goes red when an RLS policy is broken (#70).
alter policy bride_tenant on bride using (true);
