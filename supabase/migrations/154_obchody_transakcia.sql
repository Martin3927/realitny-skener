-- =====================================================================
-- 154: Prebiehajúce obchody – predaj / prenájom (pre štatistiky maklérov)
--  * obchod nesie, či ide o predaj alebo prenájom (preberá sa z ponuky, dá sa zmeniť); štatistiky v aplikácii
--    počítajú predaje a prenájmy zvlášť z dokončených obchodov
-- =====================================================================
alter table public.obchody add column if not exists transakcia text not null default 'predaj';
alter table public.obchody drop constraint if exists obchody_transakcia;
alter table public.obchody add constraint obchody_transakcia check (transakcia in ('predaj', 'prenajom'));
update public.obchody o set transakcia = 'prenajom' from public.nehnutelnosti n where n.id = o.nehnutelnost_id and n.transakcia = 'prenajom' and o.transakcia <> 'prenajom';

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
    insert into obchody (kancelaria_id, nehnutelnost_id, makler_id, transakcia, nazov, vytvoril)
    values (v_kanc, v_nehn, v_makler, case when n.transakcia = 'prenajom' then 'prenajom' else 'predaj' end, left(coalesce(nullif(trim(p->>'nazov'), ''), nullif(trim(n.nazov), ''), concat_ws(', ', coalesce(n.typ, 'Nehnuteľnosť'), nullif(n.obec, ''))), 200), auth.uid())
    returning * into o;
    v_id := o.id;
  end if;

  update obchody set
    nehnutelnost_id = v_nehn,
    makler_id = v_makler,
    zdielane = v_zdiel,
    nazov = case when coalesce(trim(p->>'nazov'), '') <> '' then left(trim(p->>'nazov'), 200) else nazov end,
    stav = v_stav,
    transakcia = case when p->>'transakcia' in ('predaj', 'prenajom') then p->>'transakcia' else transakcia end,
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
