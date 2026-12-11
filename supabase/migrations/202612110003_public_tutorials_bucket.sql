-- V0.5.5: Public read-only storage bucket for API Key tutorial MP4 videos
-- Upload doubao.mp4, wanx.mp4, deepseek.mp4, openai.mp4 to this bucket and the app will download, cache, and play them natively.

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
    'tutorials',
    'tutorials',
    true,
    52428800,
    array['video/mp4', 'video/quicktime']
)
on conflict (id) do update set
    public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "snapocr_tutorials_public_read" on storage.objects;
create policy "snapocr_tutorials_public_read"
on storage.objects for select
to public
using (bucket_id = 'tutorials');
