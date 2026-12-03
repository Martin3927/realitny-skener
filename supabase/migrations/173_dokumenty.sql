-- =====================================================================
-- 173: Dokumenty – manuály a podklady kancelárie (napr. Manuál Týpka – Realitný skener, Telefonáty pre maklérov)
--  * dokumenty sú rozdelené do podrubrík; v podrubrike môže byť viac PDF
--  * čítať môžu všetci aktívni makléri kancelárie, len v aplikácii (pdf.js do obrázkov) – odkaz na stiahnutie nie je
--  * podrubriky a PDF pridáva, mení, presúva a maže len administrátor kancelárie
--  * súbory sú v súkromnom úložisku dokumenty/<kancelária>/<náhodný kľúč>.pdf; iná kancelária nevidí nič
--  * zápis ide len cez funkcie (tabuľky sa priamo meniť nedajú)
-- =====================================================================
create table if not exists public.dokumenty_rubriky (
  id bigint generated always as identity primary key,
  kancelaria_id bigint not null references public.kancelarie(id) on delete cascade,
  nazov text not null check (length(nazov) between 1 and 120),
  popis text check (popis is null or length(popis) <= 300),
  ikona text not null default 'dokument' check (ikona ~ '^[a-z]{1,20}$'),
  poradie int not null default 0,
  vytvoril uuid,
  vytvorene timestamptz not null default now(),
  upravene timestamptz not null default now()
);
create index if not exists dokumenty_rubriky_kancelaria on public.dokumenty_rubriky (kancelaria_id, poradie);

create table if not exists public.dokumenty (
  id bigint generated always as identity primary key,
  kancelaria_id bigint not null references public.kancelarie(id) on delete cascade,
  rubrika_id bigint not null references public.dokumenty_rubriky(id) on delete cascade,
  nazov text not null check (length(nazov) between 1 and 160),
  popis text check (popis is null or length(popis) <= 300),
  cesta text not null unique check (length(cesta) <= 200),
  velkost bigint check (velkost is null or velkost >= 0),
  strany int check (strany is null or strany between 1 and 5000),
  poradie int not null default 0,
  nahral uuid,
  nahrane timestamptz not null default now(),
  upravene timestamptz not null default now()
);
create index if not exists dokumenty_kancelaria on public.dokumenty (kancelaria_id, rubrika_id, poradie);

alter table public.dokumenty_rubriky enable row level security;
alter table public.dokumenty enable row level security;
drop policy if exists dokumenty_rubriky_citat on public.dokumenty_rubriky;
create policy dokumenty_rubriky_citat on public.dokumenty_rubriky for select to authenticated
  using (kancelaria_id = (select public.aktivna_kancelaria()) and (select public.ja_aktivny()));
drop policy if exists dokumenty_citat on public.dokumenty;
create policy dokumenty_citat on public.dokumenty for select to authenticated
  using (kancelaria_id = (select public.aktivna_kancelaria()) and (select public.ja_aktivny()));
revoke all on public.dokumenty_rubriky, public.dokumenty from public, anon, authenticated;
grant select on public.dokumenty_rubriky, public.dokumenty to authenticated;

-- ---------------------------------------------------------------- úložisko PDF
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('dokumenty', 'dokumenty', false, 52428800, array['application/pdf'])
on conflict (id) do nothing;

-- smie prihlásený pracovať so súborom? cesta <kancelária>/<kľúč>.pdf v aktívnej kancelárii;
-- zápis a mazanie len administrátor, čítanie administrátor a každý aktívny maklér, ak je súbor zapísaný ako dokument
create or replace function public._dokument_subor(p_name text, p_zapis boolean) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare v_kanc bigint := aktivna_kancelaria();
begin
  if auth.uid() is null or v_kanc is null or coalesce(p_name, '') !~ '^\d{1,18}/[a-z0-9-]{8,64}\.pdf$'
     or split_part(p_name, '/', 1) <> v_kanc::text or not ja_aktivny() then return false; end if;
  if ja_admin() then return true; end if;
  if p_zapis then return false; end if;
  return exists (select 1 from dokumenty d where d.cesta = p_name and d.kancelaria_id = v_kanc);
end $$;
revoke execute on function public._dokument_subor(text, boolean) from public, anon;
grant execute on function public._dokument_subor(text, boolean) to authenticated;

drop policy if exists dokumenty_subory_nahrat on storage.objects;
create policy dokumenty_subory_nahrat on storage.objects for insert to authenticated
  with check (bucket_id = 'dokumenty' and public._dokument_subor(name, true));
drop policy if exists dokumenty_subory_citat on storage.objects;
create policy dokumenty_subory_citat on storage.objects for select to authenticated
  using (bucket_id = 'dokumenty' and public._dokument_subor(name, false));
drop policy if exists dokumenty_subory_zmazat on storage.objects;
create policy dokumenty_subory_zmazat on storage.objects for delete to authenticated
  using (bucket_id = 'dokumenty' and public._dokument_subor(name, true));

-- ---------------------------------------------------------------- funkcie (len administrátor kancelárie)
create or replace function public._dokumenty_admin() returns bigint
language plpgsql stable security definer set search_path = public as $$
begin
  perform _over_aktivny();
  if not ja_admin() then raise exception 'Dokumenty môže pridávať a meniť len administrátor kancelárie.' using errcode = '42501'; end if;
  return aktivna_kancelaria();
end $$;
revoke execute on function public._dokumenty_admin() from public, anon, authenticated;

-- nová podrubrika alebo úprava (názov, popis, ikona)
create or replace function public.dokumenty_rubrika_ulozit(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_kanc bigint := _dokumenty_admin(); v_id bigint := nullif(p->>'id', '')::bigint;
  v_nazov text := left(nullif(trim(coalesce(p->>'nazov', '')), ''), 120);
  v_popis text := left(nullif(trim(coalesce(p->>'popis', '')), ''), 300);
  v_ikona text := coalesce(nullif(p->>'ikona', ''), 'dokument');
begin
  if v_nazov is null then raise exception 'Doplň názov podrubriky.' using errcode = '22023'; end if;
  if v_ikona not in ('dokument', 'kniha', 'telefon', 'zmluva', 'skola', 'ziarovka', 'dom', 'paragraf') then v_ikona := 'dokument'; end if;
  if v_id is null then
    if (select count(*) from dokumenty_rubriky where kancelaria_id = v_kanc) >= 100 then raise exception 'Podrubrík je už priveľa (najviac 100).'; end if;
    insert into dokumenty_rubriky (kancelaria_id, nazov, popis, ikona, poradie, vytvoril)
    values (v_kanc, v_nazov, v_popis, v_ikona, coalesce((select max(poradie) + 1 from dokumenty_rubriky where kancelaria_id = v_kanc), 1), auth.uid())
    returning id into v_id;
  else
    update dokumenty_rubriky set nazov = v_nazov, popis = v_popis, ikona = v_ikona, upravene = now()
     where id = v_id and kancelaria_id = v_kanc;
    if not found then raise exception 'Podrubrika sa nenašla.'; end if;
  end if;
  return v_id;
end $$;

-- zmazanie podrubriky aj s jej dokumentmi; vráti cesty súborov, ktoré aplikácia zmaže z úložiska
create or replace function public.dokumenty_rubrika_zmazat(p_id bigint) returns text[]
language plpgsql security definer set search_path = public as $$
declare v_kanc bigint := _dokumenty_admin(); v_cesty text[];
begin
  if not exists (select 1 from dokumenty_rubriky where id = p_id and kancelaria_id = v_kanc) then raise exception 'Podrubrika sa nenašla.'; end if;
  select coalesce(array_agg(cesta), '{}') into v_cesty from dokumenty where rubrika_id = p_id and kancelaria_id = v_kanc;
  delete from dokumenty_rubriky where id = p_id and kancelaria_id = v_kanc;
  return v_cesty;
end $$;

-- nový dokument (PDF je už nahraté v úložisku) alebo úprava: názov, popis, presun do inej podrubriky,
-- nahradenie novou verziou PDF (cesta, velkost, strany). Vráti id a pri nahradení starú cestu na zmazanie.
create or replace function public.dokument_ulozit(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_kanc bigint := _dokumenty_admin(); v_id bigint := nullif(p->>'id', '')::bigint; d dokumenty;
  v_rub bigint := nullif(p->>'rubrika_id', '')::bigint;
  v_nazov text := left(nullif(trim(coalesce(p->>'nazov', '')), ''), 160);
  v_popis text := left(nullif(trim(coalesce(p->>'popis', '')), ''), 300);
  v_cesta text := nullif(p->>'cesta', '');
  v_velkost bigint := nullif(p->>'velkost', '')::bigint;
  v_strany int := nullif(p->>'strany', '')::int;
  v_stara text;
begin
  if v_nazov is null then raise exception 'Doplň názov dokumentu.' using errcode = '22023'; end if;
  if v_cesta is not null and (v_cesta !~ ('^' || v_kanc::text || '/[a-z0-9-]{8,64}\.pdf$')) then raise exception 'Neplatný súbor dokumentu.' using errcode = '22023'; end if;
  if v_strany is not null and (v_strany < 1 or v_strany > 5000) then v_strany := null; end if;
  if v_velkost is not null and v_velkost < 0 then v_velkost := null; end if;
  if v_id is null then
    if v_cesta is null then raise exception 'Chýba nahraté PDF.' using errcode = '22023'; end if;
    if not exists (select 1 from dokumenty_rubriky where id = v_rub and kancelaria_id = v_kanc) then raise exception 'Podrubrika sa nenašla.'; end if;
    if (select count(*) from dokumenty where rubrika_id = v_rub) >= 200 then raise exception 'V podrubrike je už priveľa dokumentov (najviac 200).'; end if;
    insert into dokumenty (kancelaria_id, rubrika_id, nazov, popis, cesta, velkost, strany, poradie, nahral)
    values (v_kanc, v_rub, v_nazov, v_popis, v_cesta, v_velkost, v_strany,
            coalesce((select max(poradie) + 1 from dokumenty where rubrika_id = v_rub), 1), auth.uid())
    returning id into v_id;
  else
    select * into d from dokumenty where id = v_id and kancelaria_id = v_kanc for update;
    if not found then raise exception 'Dokument sa nenašiel.'; end if;
    if v_rub is not null and v_rub <> d.rubrika_id then
      if not exists (select 1 from dokumenty_rubriky where id = v_rub and kancelaria_id = v_kanc) then raise exception 'Podrubrika sa nenašla.'; end if;
    else
      v_rub := d.rubrika_id;
    end if;
    if v_cesta is not null and v_cesta <> d.cesta then v_stara := d.cesta; end if;
    update dokumenty set nazov = v_nazov, popis = v_popis,
           poradie = case when v_rub <> rubrika_id then coalesce((select max(poradie) + 1 from dokumenty where rubrika_id = v_rub), 1) else poradie end,
           rubrika_id = v_rub,
           cesta = coalesce(v_cesta, cesta),
           velkost = case when v_stara is not null then v_velkost else velkost end,
           strany = case when v_stara is not null then v_strany else strany end,
           nahrane = case when v_stara is not null then now() else nahrane end,
           nahral = case when v_stara is not null then auth.uid() else nahral end,
           upravene = now()
     where id = v_id;
  end if;
  return jsonb_build_object('id', v_id, 'stara_cesta', v_stara);
end $$;

-- zmazanie dokumentu; vráti cestu súboru, ktorý aplikácia zmaže z úložiska
create or replace function public.dokument_zmazat(p_id bigint) returns text
language plpgsql security definer set search_path = public as $$
declare v_kanc bigint := _dokumenty_admin(); v_cesta text;
begin
  delete from dokumenty where id = p_id and kancelaria_id = v_kanc returning cesta into v_cesta;
  if v_cesta is null then raise exception 'Dokument sa nenašiel.'; end if;
  return v_cesta;
end $$;

-- poradie podrubrík (p_rubrika null) alebo dokumentov v podrubrike – zoznam id v novom poradí
create or replace function public.dokumenty_poradie(p_rubrika bigint, p_ids bigint[]) returns void
language plpgsql security definer set search_path = public as $$
declare v_kanc bigint := _dokumenty_admin();
begin
  if p_rubrika is null then
    update dokumenty_rubriky r set poradie = x.n, upravene = now()
      from unnest(coalesce(p_ids, '{}')) with ordinality as x(id, n)
     where r.id = x.id and r.kancelaria_id = v_kanc;
  else
    update dokumenty d set poradie = x.n
      from unnest(coalesce(p_ids, '{}')) with ordinality as x(id, n)
     where d.id = x.id and d.rubrika_id = p_rubrika and d.kancelaria_id = v_kanc;
  end if;
end $$;

revoke execute on function public.dokumenty_rubrika_ulozit(jsonb), public.dokumenty_rubrika_zmazat(bigint), public.dokument_ulozit(jsonb),
  public.dokument_zmazat(bigint), public.dokumenty_poradie(bigint, bigint[]) from public, anon;
grant execute on function public.dokumenty_rubrika_ulozit(jsonb), public.dokumenty_rubrika_zmazat(bigint), public.dokument_ulozit(jsonb),
  public.dokument_zmazat(bigint), public.dokumenty_poradie(bigint, bigint[]) to authenticated;

-- ---------------------------------------------------------------- prvé dve podrubriky pre Alpha Reality (kancelária 1)
insert into public.dokumenty_rubriky (kancelaria_id, nazov, popis, ikona, poradie)
select 1, x.nazov, x.popis, x.ikona, x.poradie
  from (values ('Manuál Týpka – Realitný skener', 'Ako pracovať v Realitnom skeneri.', 'kniha', 1),
               ('Telefonáty pre maklérov', 'Podklady k telefonátom s predávajúcimi a klientmi.', 'telefon', 2)) as x(nazov, popis, ikona, poradie)
 where exists (select 1 from public.kancelarie where id = 1)
   and not exists (select 1 from public.dokumenty_rubriky where kancelaria_id = 1);
