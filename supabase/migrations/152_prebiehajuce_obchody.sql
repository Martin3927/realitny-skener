-- =====================================================================
-- 152: Prebiehajúce obchody
--  * obchod = nehnuteľnosť od dohody s kupujúcim po odovzdanie: predávajúci (z ponuky), kupujúci, dohodnutá cena
--    a provízia (z ponuky, dá sa upraviť), dohoda o sprostredkovaní, rezervačná dohoda, stav obchodu, financovanie s poznámkami
--  * založí ho maklér ponuky (alebo administrátor) priamo z ponuky alebo v sekcii Prebiehajúce obchody (aj bez ponuky)
--  * maklér vidí svoje obchody, administrátor všetky; administrátor môže obchod sprístupniť ďalším maklérom
--    kancelárie (len na čítanie) a zmeniť zodpovedného makléra
--  * sekcia patrí k Nehnuteľnostiam (ma_pristup('nehnutelnosti')), údaje ostávajú v kancelárii
-- =====================================================================
create table if not exists public.obchody (
  id bigint generated always as identity primary key,
  kancelaria_id bigint not null references public.kancelarie(id) on delete cascade,
  nehnutelnost_id bigint references public.nehnutelnosti(id) on delete set null,
  makler_id uuid references public.makleri(id) on delete set null,
  nazov text not null check (length(nazov) between 1 and 200),
  stav text not null default 'dohoda' check (stav in ('dohoda', 'rezervacia', 'financovanie', 'zmluvy', 'kataster', 'odovzdanie', 'dokonceny', 'zruseny')),
  predavajuci_meno text check (predavajuci_meno is null or length(predavajuci_meno) <= 200),
  predavajuci_telefon text check (predavajuci_telefon is null or length(predavajuci_telefon) <= 60),
  predavajuci_email text check (predavajuci_email is null or length(predavajuci_email) <= 160),
  kupujuci_meno text check (kupujuci_meno is null or length(kupujuci_meno) <= 200),
  kupujuci_telefon text check (kupujuci_telefon is null or length(kupujuci_telefon) <= 60),
  kupujuci_email text check (kupujuci_email is null or length(kupujuci_email) <= 160),
  cena numeric check (cena is null or cena >= 0),
  provizia numeric check (provizia is null or provizia >= 0),
  provizia_typ text not null default 'eur' check (provizia_typ in ('eur', 'pct')),
  sprostredkovanie boolean not null default false,          -- dohoda o sprostredkovaní je podpísaná
  sprostredkovanie_typ text check (sprostredkovanie_typ is null or length(sprostredkovanie_typ) <= 60),
  sprostredkovanie_do date,
  rezervacna boolean not null default false,                -- rezervačná dohoda je podpísaná
  rezervacna_datum date,
  rezervacna_do date,
  rezervacny_poplatok numeric check (rezervacny_poplatok is null or rezervacny_poplatok >= 0),
  financovanie text check (financovanie is null or financovanie in ('hotovost', 'hypoteka', 'kombinacia', 'ine')),
  financovanie_banka text check (financovanie_banka is null or length(financovanie_banka) <= 120),
  financovanie_poznamka text check (financovanie_poznamka is null or length(financovanie_poznamka) <= 3000),
  poznamka text check (poznamka is null or length(poznamka) <= 3000),
  zdielane uuid[] not null default '{}' check (cardinality(zdielane) <= 30),
  vytvoril uuid,
  vytvorene timestamptz not null default now(),
  upravene timestamptz not null default now(),
  uzavrete timestamptz                                      -- kedy prešiel do stavu dokončený / zrušený
);
create index if not exists obchody_kancelaria on public.obchody (kancelaria_id);
create index if not exists obchody_makler on public.obchody (makler_id);
create index if not exists obchody_nehnutelnost on public.obchody (nehnutelnost_id);
create index if not exists obchody_zdielane on public.obchody using gin (zdielane);
alter table public.obchody enable row level security;

drop policy if exists obchody_citat on public.obchody;
create policy obchody_citat on public.obchody for select to authenticated
  using (kancelaria_id = (select public.aktivna_kancelaria()) and (select public.ja_aktivny()) and (select public.ma_pristup('nehnutelnosti'))
         and ((select public.ja_admin()) or makler_id = (select auth.uid()) or (select auth.uid()) = any(zdielane)));
revoke all on public.obchody from anon, authenticated;
grant select on public.obchody to authenticated;

-- kolegovia, ktorým sa dá obchod sprístupniť: aktívni makléri tej istej kancelárie okrem zodpovedného makléra
create or replace function public._obchod_kolegovia(p_kancelaria bigint, p_makler uuid, p_ids uuid[]) returns uuid[]
language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(distinct m.id), '{}')
  from makleri m
  where m.id = any(coalesce(p_ids, '{}')) and m.aktivny and m.kancelaria_id = p_kancelaria and m.id is distinct from p_makler
$$;
revoke execute on function public._obchod_kolegovia(bigint, uuid, uuid[]) from public, anon, authenticated;

-- uloženie obchodu (nový aj úprava). Mení ho zodpovedný maklér alebo administrátor;
-- zodpovedného makléra a sprístupnenie kolegom (zdielane) nastavuje len administrátor.
create or replace function public.ulozit_obchod(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint := nullif(p->>'id', '')::bigint; o obchody; n nehnutelnosti; v_admin boolean := ja_admin();
  v_kanc bigint := aktivna_kancelaria(); v_nehn bigint := nullif(p->>'nehnutelnost_id', '')::bigint;
  v_makler uuid; v_stav text; v_zdiel uuid[];
begin
  perform _over_aktivny();
  if not ma_pristup('nehnutelnosti') then raise exception 'Nemáš prístup k ponukám.' using errcode = '42501'; end if;
  if jsonb_typeof(coalesce(p, 'null')) <> 'object' then raise exception 'Chýbajú údaje obchodu.'; end if;

  if v_id is not null then
    select * into o from obchody where id = v_id for update;
    if not found or o.kancelaria_id <> v_kanc then raise exception 'Obchod sa nenašiel.'; end if;
    if not (v_admin or o.makler_id = auth.uid()) then raise exception 'Obchod môže upraviť jeho maklér alebo administrátor.' using errcode = '42501'; end if;
    if not (p ? 'nehnutelnost_id') then v_nehn := o.nehnutelnost_id; end if;
  end if;

  if v_nehn is not null and (v_id is null or v_nehn is distinct from o.nehnutelnost_id) then
    select * into n from nehnutelnosti where id = v_nehn;
    if not found or n.kancelaria_id <> v_kanc then raise exception 'Ponuka sa nenašla.'; end if;
    if not (v_admin or n.makler_id = auth.uid()) then raise exception 'Obchod k ponuke môže založiť jej maklér alebo administrátor.' using errcode = '42501'; end if;
    if exists (select 1 from obchody x where x.nehnutelnost_id = v_nehn and x.stav not in ('dokonceny', 'zruseny') and x.id is distinct from v_id) then
      raise exception 'Táto ponuka už má prebiehajúci obchod.';
    end if;
  end if;

  if coalesce(trim(p->>'nazov'), '') = '' and v_id is null and n.id is null then raise exception 'Napíš, o akú nehnuteľnosť ide.'; end if;
  v_stav := coalesce(nullif(p->>'stav', ''), o.stav, 'dohoda');
  if v_stav not in ('dohoda', 'rezervacia', 'financovanie', 'zmluvy', 'kataster', 'odovzdanie', 'dokonceny', 'zruseny') then raise exception 'Neznámy stav obchodu.'; end if;
  if p->>'financovanie' is not null and p->>'financovanie' not in ('', 'hotovost', 'hypoteka', 'kombinacia', 'ine') then raise exception 'Neznámy spôsob financovania.'; end if;
  if coalesce(nullif(p->>'cena', '')::numeric, 0) < 0 or coalesce(nullif(p->>'provizia', '')::numeric, 0) < 0
     or coalesce(nullif(p->>'rezervacny_poplatok', '')::numeric, 0) < 0 then raise exception 'Suma nemôže byť záporná.'; end if;
  if p->>'provizia_typ' = 'pct' and coalesce(nullif(p->>'provizia', '')::numeric, 0) > 100 then raise exception 'Provízia v percentách môže byť najviac 100.'; end if;

  -- zodpovedný maklér: administrátor ho vyberie, inak maklér ponuky (pri novom) alebo ten, kto obchod zakladá
  if v_admin and p ? 'makler_id' then
    v_makler := nullif(p->>'makler_id', '')::uuid;
    if v_makler is not null and not exists (select 1 from makleri m where m.id = v_makler and m.kancelaria_id = v_kanc) then raise exception 'Maklér nie je z tejto kancelárie.'; end if;
  elsif v_id is not null then v_makler := o.makler_id;
  else v_makler := case when v_admin then coalesce(n.makler_id, auth.uid()) else auth.uid() end;
  end if;

  if v_admin and p ? 'zdielane' then
    v_zdiel := _obchod_kolegovia(v_kanc, v_makler, array(select x::uuid from jsonb_array_elements_text(case when jsonb_typeof(p->'zdielane') = 'array' then p->'zdielane' else '[]'::jsonb end) x));
  else
    v_zdiel := _obchod_kolegovia(v_kanc, v_makler, coalesce(o.zdielane, '{}'));
  end if;

  if v_id is null then
    insert into obchody (kancelaria_id, nehnutelnost_id, makler_id, nazov, vytvoril)
    values (v_kanc, v_nehn, v_makler, left(coalesce(nullif(trim(p->>'nazov'), ''), nullif(trim(n.nazov), ''), concat_ws(', ', coalesce(n.typ, 'Nehnuteľnosť'), nullif(n.obec, ''))), 200), auth.uid())
    returning * into o;
    v_id := o.id;
  end if;

  update obchody set
    nehnutelnost_id = v_nehn,
    makler_id = v_makler,
    zdielane = v_zdiel,
    nazov = case when coalesce(trim(p->>'nazov'), '') <> '' then left(trim(p->>'nazov'), 200) else nazov end,
    stav = v_stav,
    uzavrete = case when v_stav in ('dokonceny', 'zruseny') then coalesce(case when o.stav = v_stav then o.uzavrete end, now()) end,
    predavajuci_meno = case when p ? 'predavajuci_meno' then nullif(left(trim(coalesce(p->>'predavajuci_meno', '')), 200), '') else predavajuci_meno end,
    predavajuci_telefon = case when p ? 'predavajuci_telefon' then nullif(left(trim(coalesce(p->>'predavajuci_telefon', '')), 60), '') else predavajuci_telefon end,
    predavajuci_email = case when p ? 'predavajuci_email' then nullif(left(trim(coalesce(p->>'predavajuci_email', '')), 160), '') else predavajuci_email end,
    kupujuci_meno = case when p ? 'kupujuci_meno' then nullif(left(trim(coalesce(p->>'kupujuci_meno', '')), 200), '') else kupujuci_meno end,
    kupujuci_telefon = case when p ? 'kupujuci_telefon' then nullif(left(trim(coalesce(p->>'kupujuci_telefon', '')), 60), '') else kupujuci_telefon end,
    kupujuci_email = case when p ? 'kupujuci_email' then nullif(left(trim(coalesce(p->>'kupujuci_email', '')), 160), '') else kupujuci_email end,
    cena = case when p ? 'cena' then nullif(p->>'cena', '')::numeric else cena end,
    provizia = case when p ? 'provizia' then nullif(p->>'provizia', '')::numeric else provizia end,
    provizia_typ = case when p->>'provizia_typ' in ('eur', 'pct') then p->>'provizia_typ' else provizia_typ end,
    sprostredkovanie = case when p ? 'sprostredkovanie' then coalesce((p->>'sprostredkovanie')::boolean, false) else sprostredkovanie end,
    sprostredkovanie_typ = case when p ? 'sprostredkovanie_typ' then nullif(left(trim(coalesce(p->>'sprostredkovanie_typ', '')), 60), '') else sprostredkovanie_typ end,
    sprostredkovanie_do = case when p ? 'sprostredkovanie_do' then nullif(p->>'sprostredkovanie_do', '')::date else sprostredkovanie_do end,
    rezervacna = case when p ? 'rezervacna' then coalesce((p->>'rezervacna')::boolean, false) else rezervacna end,
    rezervacna_datum = case when p ? 'rezervacna_datum' then nullif(p->>'rezervacna_datum', '')::date else rezervacna_datum end,
    rezervacna_do = case when p ? 'rezervacna_do' then nullif(p->>'rezervacna_do', '')::date else rezervacna_do end,
    rezervacny_poplatok = case when p ? 'rezervacny_poplatok' then nullif(p->>'rezervacny_poplatok', '')::numeric else rezervacny_poplatok end,
    financovanie = case when p ? 'financovanie' then nullif(p->>'financovanie', '') else financovanie end,
    financovanie_banka = case when p ? 'financovanie_banka' then nullif(left(trim(coalesce(p->>'financovanie_banka', '')), 120), '') else financovanie_banka end,
    financovanie_poznamka = case when p ? 'financovanie_poznamka' then nullif(left(trim(coalesce(p->>'financovanie_poznamka', '')), 3000), '') else financovanie_poznamka end,
    poznamka = case when p ? 'poznamka' then nullif(left(trim(coalesce(p->>'poznamka', '')), 3000), '') else poznamka end,
    upravene = now()
  where id = v_id;
  return v_id;
end $$;
revoke execute on function public.ulozit_obchod(jsonb) from public, anon;
grant execute on function public.ulozit_obchod(jsonb) to authenticated;

-- zmazanie obchodu: administrátor, alebo maklér svoj vlastný
create or replace function public.zmazat_obchod(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare o obchody;
begin
  perform _over_aktivny();
  select * into o from obchody where id = p_id for update;
  if not found or o.kancelaria_id <> aktivna_kancelaria() or not ma_pristup('nehnutelnosti') then raise exception 'Obchod sa nenašiel.'; end if;
  if not (ja_admin() or o.makler_id = auth.uid()) then raise exception 'Obchod môže zmazať jeho maklér alebo administrátor.' using errcode = '42501'; end if;
  delete from obchody where id = p_id;
end $$;
revoke execute on function public.zmazat_obchod(bigint) from public, anon;
grant execute on function public.zmazat_obchod(bigint) to authenticated;
