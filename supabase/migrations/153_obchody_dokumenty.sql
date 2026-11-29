-- =====================================================================
-- 153: Prebiehajúce obchody – priložené dokumenty (dohoda o sprostredkovaní, rezervačná dohoda, iné)
--  * súbory sú v súkromnom úložisku obchody/<kancelária>/<obchod>/<súbor>; zoznam je v obchody.dokumenty [{cesta, nazov, druh}]
--  * nahrať a zmazať smie maklér obchodu alebo administrátor, otvoriť každý, kto obchod vidí (aj maklér, ktorému ho administrátor sprístupnil)
-- =====================================================================
alter table public.obchody add column if not exists dokumenty jsonb not null default '[]';
alter table public.obchody drop constraint if exists obchody_dokumenty_pole;
alter table public.obchody add constraint obchody_dokumenty_pole
  check (jsonb_typeof(dokumenty) = 'array' and jsonb_array_length(dokumenty) <= 20 and length(dokumenty::text) <= 8000);

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('obchody', 'obchody', false, 20971520, array['application/pdf', 'image/jpeg', 'image/png', 'image/webp',
  'application/msword', 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'])
on conflict (id) do nothing;

create or replace function public._obchod_subor(p_name text, p_zapis boolean) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare f text[] := storage.foldername(p_name); o obchody;
begin
  if auth.uid() is null or coalesce(array_length(f, 1), 0) <> 2 or f[1] !~ '^\d{1,18}$' or f[2] !~ '^\d{1,18}$' or position('..' in p_name) > 0 then return false; end if;
  select * into o from obchody where id = f[2]::bigint and kancelaria_id = f[1]::bigint;
  if not found or o.kancelaria_id <> aktivna_kancelaria() or not ja_aktivny() or not ma_pristup('nehnutelnosti') then return false; end if;
  if ja_admin() or o.makler_id = auth.uid() then return true; end if;
  return not p_zapis and auth.uid() = any(o.zdielane);
end $$;
revoke execute on function public._obchod_subor(text, boolean) from public, anon;
grant execute on function public._obchod_subor(text, boolean) to authenticated;

drop policy if exists obchody_subory_nahrat on storage.objects;
create policy obchody_subory_nahrat on storage.objects for insert to authenticated
  with check (bucket_id = 'obchody' and public._obchod_subor(name, true));
drop policy if exists obchody_subory_citat on storage.objects;
create policy obchody_subory_citat on storage.objects for select to authenticated
  using (bucket_id = 'obchody' and public._obchod_subor(name, false));
drop policy if exists obchody_subory_zmazat on storage.objects;
create policy obchody_subory_zmazat on storage.objects for delete to authenticated
  using (bucket_id = 'obchody' and public._obchod_subor(name, true));

-- zoznam dokumentov obchodu (celý naraz); berie len súbory z priečinka tohto obchodu
create or replace function public.obchod_dokumenty(p_id bigint, p_dokumenty jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare o obchody; d jsonb; cesta text;
begin
  perform _over_aktivny();
  select * into o from obchody where id = p_id for update;
  if not found or o.kancelaria_id <> aktivna_kancelaria() or not ma_pristup('nehnutelnosti') then raise exception 'Obchod sa nenašiel.'; end if;
  if not (ja_admin() or o.makler_id = auth.uid()) then raise exception 'Dokumenty môže meniť maklér obchodu alebo administrátor.' using errcode = '42501'; end if;
  if jsonb_typeof(coalesce(p_dokumenty, 'null')) <> 'array' then raise exception 'Chýba zoznam dokumentov.'; end if;
  if jsonb_array_length(p_dokumenty) > 20 then raise exception 'Pri obchode môže byť najviac 20 dokumentov.'; end if;
  cesta := o.kancelaria_id::text || '/' || o.id::text || '/';
  select coalesce(jsonb_agg(jsonb_build_object('cesta', x->>'cesta', 'nazov', left(coalesce(nullif(trim(x->>'nazov'), ''), 'dokument'), 120),
           'druh', case when x->>'druh' in ('sprostredkovanie', 'rezervacna') then x->>'druh' else 'ine' end) order by n), '[]')
    into d
    from jsonb_array_elements(p_dokumenty) with ordinality as t(x, n)
   where jsonb_typeof(x) = 'object' and starts_with(coalesce(x->>'cesta', ''), cesta) and length(x->>'cesta') <= 200 and position('..' in x->>'cesta') = 0;
  update obchody set dokumenty = d, upravene = now() where id = o.id;
  return d;
end $$;
revoke execute on function public.obchod_dokumenty(bigint, jsonb) from public, anon;
grant execute on function public.obchod_dokumenty(bigint, jsonb) to authenticated;
