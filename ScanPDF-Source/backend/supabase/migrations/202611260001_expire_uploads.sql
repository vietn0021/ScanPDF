alter table public.cloud_documents
  add column if not exists pending_touched_at timestamptz;

update public.cloud_documents
set pending_touched_at = created_at
where pending_touched_at is null;

alter table public.cloud_documents
  alter column pending_touched_at set default now(),
  alter column pending_touched_at set not null,
  drop constraint if exists cloud_documents_status_check;

alter table public.cloud_documents
  add constraint cloud_documents_status_check check (status in ('pending', 'ready', 'purging'));

create index if not exists scanpdf_pending_expiry
  on public.cloud_documents (pending_touched_at, id)
  where status in ('pending', 'purging');

create or replace function public.scanpdf_reserve_document(
  p_row jsonb, p_max_count int, p_max_bytes bigint
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  candidate public.cloud_documents;
  existing public.cloud_documents;
  document_count bigint;
  total_bytes bigint;
begin
  candidate := pg_catalog.jsonb_populate_record(null::public.cloud_documents, p_row);
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(candidate.owner_id::text, 0));

  select * into existing from public.cloud_documents
    where owner_id = candidate.owner_id and upload_id = candidate.upload_id
    for update;
  if found then
    if existing.status = 'purging' then
      raise exception 'ScanPDF expired upload being purged' using errcode = 'SPQ02';
    end if;
    if existing.status = 'pending'
      and existing.filename = candidate.filename
      and existing.sha256 = candidate.sha256
      and existing.byte_size = candidate.byte_size then
      update public.cloud_documents set pending_touched_at = now() where id = existing.id;
    end if;
    return pg_catalog.to_jsonb(existing);
  end if;

  select count(*), coalesce(sum(byte_size), 0) into document_count, total_bytes
    from public.cloud_documents where owner_id = candidate.owner_id;
  if document_count >= p_max_count or total_bytes + candidate.byte_size > p_max_bytes then
    raise exception 'ScanPDF quota exceeded' using errcode = 'SPQ01';
  end if;

  insert into public.cloud_documents
    (id, owner_id, upload_id, filename, page_count, byte_size, sha256, object_key, status)
    values (candidate.id, candidate.owner_id, candidate.upload_id, candidate.filename,
      candidate.page_count, candidate.byte_size, candidate.sha256, candidate.object_key, 'pending')
    returning * into existing;
  return pg_catalog.to_jsonb(existing);
end;
$$;

create or replace function public.scanpdf_claim_expired_uploads()
returns table (id uuid, object_key text)
language sql
security definer
set search_path = ''
as $$
  with expired as (
    select d.id
    from public.cloud_documents d
    where (d.status = 'pending' and d.pending_touched_at < now() - interval '24 hours')
      or (d.status = 'purging' and d.pending_touched_at < now() - interval '10 minutes')
    order by d.pending_touched_at, d.id
    limit 20
    for update skip locked
  )
  update public.cloud_documents d
  set status = 'purging', pending_touched_at = now()
  from expired
  where d.id = expired.id
  returning d.id, d.object_key;
$$;

revoke all on function public.scanpdf_reserve_document(jsonb, int, bigint) from public, anon, authenticated;
grant execute on function public.scanpdf_reserve_document(jsonb, int, bigint) to service_role;
revoke all on function public.scanpdf_claim_expired_uploads() from public, anon, authenticated;
grant execute on function public.scanpdf_claim_expired_uploads() to service_role;
