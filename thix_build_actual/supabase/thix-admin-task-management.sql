-- THIX PAY: Admin task creation, expiry and attachments
-- Run after the existing THIX PAY base schema and account activation migrations.

ALTER TABLE public.tasks
  ADD COLUMN IF NOT EXISTS expires_at timestamptz,
  ADD COLUMN IF NOT EXISTS attachment_path text,
  ADD COLUMN IF NOT EXISTS attachment_name text,
  ADD COLUMN IF NOT EXISTS updated_at timestamptz NOT NULL DEFAULT now();

CREATE INDEX IF NOT EXISTS tasks_active_expiry_idx
  ON public.tasks(active, expires_at);

-- Replace the old read policy so expired tasks are no longer visible.
DROP POLICY IF EXISTS "tasks public read" ON public.tasks;
DROP POLICY IF EXISTS "tasks users and admins read" ON public.tasks;
CREATE POLICY "tasks users and admins read"
ON public.tasks FOR SELECT TO authenticated
USING (
  public.is_admin()
  OR (active = true AND (expires_at IS NULL OR expires_at > now()))
);

DROP POLICY IF EXISTS "tasks admins manage" ON public.tasks;
CREATE POLICY "tasks admins manage"
ON public.tasks FOR ALL TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

GRANT SELECT, INSERT, UPDATE, DELETE ON public.tasks TO authenticated;

-- Private task asset bucket. Admins upload; signed URLs are issued only for
-- attachments belonging to currently available tasks (or by an admin).
INSERT INTO storage.buckets(id, name, public, file_size_limit)
VALUES ('thix-task-assets', 'thix-task-assets', false, 20971520)
ON CONFLICT (id) DO UPDATE SET public = false, file_size_limit = 20971520;

DROP POLICY IF EXISTS "task assets admin upload" ON storage.objects;
CREATE POLICY "task assets admin upload"
ON storage.objects FOR INSERT TO authenticated
WITH CHECK (bucket_id = 'thix-task-assets' AND public.is_admin());

DROP POLICY IF EXISTS "task assets admin update" ON storage.objects;
CREATE POLICY "task assets admin update"
ON storage.objects FOR UPDATE TO authenticated
USING (bucket_id = 'thix-task-assets' AND public.is_admin())
WITH CHECK (bucket_id = 'thix-task-assets' AND public.is_admin());

DROP POLICY IF EXISTS "task assets admin delete" ON storage.objects;
CREATE POLICY "task assets admin delete"
ON storage.objects FOR DELETE TO authenticated
USING (bucket_id = 'thix-task-assets' AND public.is_admin());

DROP POLICY IF EXISTS "task assets available task read" ON storage.objects;
CREATE POLICY "task assets available task read"
ON storage.objects FOR SELECT TO authenticated
USING (
  bucket_id = 'thix-task-assets'
  AND (
    public.is_admin()
    OR EXISTS (
      SELECT 1 FROM public.tasks t
      WHERE t.attachment_path = storage.objects.name
        AND t.active = true
        AND (t.expires_at IS NULL OR t.expires_at > now())
    )
  )
);

-- Only accept submissions for tasks that are still published and not expired.
DROP POLICY IF EXISTS "submission owner insert" ON public.task_submissions;
CREATE POLICY "submission owner insert"
ON public.task_submissions FOR INSERT TO authenticated
WITH CHECK (
  user_id = (SELECT auth.uid())
  AND EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.id = (SELECT auth.uid())
      AND p.thix_id_active = true
      AND p.account_status = 'activated'
  )
  AND EXISTS (
    SELECT 1
    FROM public.tasks t
    WHERE t.id = task_submissions.task_id
      AND t.active = true
      AND (t.expires_at IS NULL OR t.expires_at > now())
  )
);
