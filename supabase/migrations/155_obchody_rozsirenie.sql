-- =====================================================================
-- 155: Prebiehajúce obchody – rozšírenie
--  * ponuková cena (pri založení z ponuky) → zľava oproti ponukovej cene v štatistikách
--  * zdroj kupujúceho (odkiaľ prišiel) a dôvod zrušenia obchodu
--  * stav ponuky ide s obchodom: obchod v rezervácii a ďalej → ponuka „rezervované“ (ak bola aktívna),
--    dokončený → „predané“, zrušený → späť „aktívne“ (ak bola rezervovaná)
--  * pripomienky do zvončeka (+ e-mail): končí rezervačná dohoda (7, 3, 1 deň a v deň konca),
--    končí dohoda o sprostredkovaní (14, 3 dni a v deň konca – ak ju už nepripomína zmluva pri ponuke)
--  * ciele maklérov na rok (provízia, počet obchodov) – nastavuje administrátor, maklér vidí svoj
-- =====================================================================
alter table public.obchody add column if not exists cena_ponuky numeric;
alter table public.obchody add column if not exists zdroj text;
alter table public.obchody add column if not exists dovod_zrusenia text;
alter table public.obchody drop constraint if exists obchody_cena_ponuky;
alter table public.obchody add constraint obchody_cena_ponuky check (cena_ponuky is null or cena_ponuky >= 0);
alter table public.obchody drop constraint if exists obchody_zdroj;
alter table public.obchody add constraint obchody_zdroj check (zdroj is null or zdroj in
  ('portaly', 'web', 'typek', 'siete', 'odporucanie', 'klient', 'tabula', 'ine'));
alter table public.obchody drop constraint if exists obchody_dovod_zrusenia;
alter table public.obchody add constraint obchody_dovod_zrusenia check (dovod_zrusenia is null or dovod_zrusenia in
  ('uver', 'kupujuci', 'predavajuci', 'cena', 'pravne', 'iny_kupujuci', 'ine'));
update public.obchody o set cena_ponuky = n.cena from public.nehnutelnosti n where n.id = o.nehnutelnost_id and o.cena_ponuky is null;

-- ---------------------------------------------------------------- uloženie obchodu
create or replace function public.ulozit_obchod(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint := nullif(p->>'id', '')::bigint; o obchody; n nehnutelnosti; v_admin boolean := ja_admin();
  v_kanc bigint := aktivna_kancelaria(); v_nehn bigint := nullif(p->>'nehnutelnost_id', '')::bigint;
  v_makler uuid; v_stav text; v_stary text; v_zdiel uuid[];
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
  v_stary := o.stav;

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
  if p->>'zdroj' is not null and p->>'zdroj' not in ('', 'portaly', 'web', 'typek', 'siete', 'odporucanie', 'klient', 'tabula', 'ine') then raise exception 'Neznámy zdroj kupujúceho.'; end if;
  if p->>'dovod_zrusenia' is not null and p->>'dovod_zrusenia' not in ('', 'uver', 'kupujuci', 'predavajuci', 'cena', 'pravne', 'iny_kupujuci', 'ine') then raise exception 'Neznámy dôvod zrušenia.'; end if;
  if coalesce(nullif(p->>'cena', '')::numeric, 0) < 0 or coalesce(nullif(p->>'provizia', '')::numeric, 0) < 0
     or coalesce(nullif(p->>'rezervacny_poplatok', '')::numeric, 0) < 0 or coalesce(nullif(p->>'cena_ponuky', '')::numeric, 0) < 0 then raise exception 'Suma nemôže byť záporná.'; end if;
  if p->>'provizia_typ' = 'pct' and coalesce(nullif(p->>'provizia', '')::numeric, 0) > 100 then raise exception 'Provízia v percentách môže byť najviac 100.'; end if;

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
    insert into obchody (kancelaria_id, nehnutelnost_id, makler_id, transakcia, cena_ponuky, nazov, vytvoril)
    values (v_kanc, v_nehn, v_makler, case when n.transakcia = 'prenajom' then 'prenajom' else 'predaj' end, n.cena,
            left(coalesce(nullif(trim(p->>'nazov'), ''), nullif(trim(n.nazov), ''), concat_ws(', ', coalesce(n.typ, 'Nehnuteľnosť'), nullif(n.obec, ''))), 200), auth.uid())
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
    dovod_zrusenia = case when v_stav <> 'zruseny' then null when p ? 'dovod_zrusenia' then nullif(p->>'dovod_zrusenia', '') else dovod_zrusenia end,
    zdroj = case when p ? 'zdroj' then nullif(p->>'zdroj', '') else zdroj end,
    cena_ponuky = case when p ? 'cena_ponuky' then nullif(p->>'cena_ponuky', '')::numeric else cena_ponuky end,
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

  -- stav ponuky ide s obchodom (len pri zmene stavu obchodu; ponuku v inom stave nemeníme)
  if v_nehn is not null and v_stav is distinct from v_stary then
    if v_stav = 'dokonceny' then
      update nehnutelnosti set stav = 'predane', upravene = now() where id = v_nehn and stav in ('aktivne', 'rezervovane', 'neaktivne');
    elsif v_stav = 'zruseny' then
      if v_stary is not null and v_stary <> 'dohoda' then
        update nehnutelnosti set stav = 'aktivne', upravene = now() where id = v_nehn and stav = 'rezervovane';
      end if;
    elsif v_stav <> 'dohoda' then
      update nehnutelnosti set stav = 'rezervovane', upravene = now() where id = v_nehn and stav = 'aktivne';
    end if;
  end if;
  -- ukončený obchod už nepripomína končiace dohody
  if v_stav in ('dokonceny', 'zruseny') then
    update pripomienky set zrusena = now() where obchod_id = v_id and druh = 'obchod' and hotovo is null and zrusena is null;
  end if;
  return v_id;
end $$;
revoke execute on function public.ulozit_obchod(jsonb) from public, anon;
grant execute on function public.ulozit_obchod(jsonb) to authenticated;

-- ---------------------------------------------------------------- pripomienky končiacich dohôd
alter table public.pripomienky add column if not exists obchod_id bigint references public.obchody(id) on delete cascade;
create index if not exists pripomienky_obchod on public.pripomienky (obchod_id) where obchod_id is not null;
alter table public.pripomienky drop constraint if exists pripomienky_druh_chk;
alter table public.pripomienky add constraint pripomienky_druh_chk check (druh = any (array['pripomienka', 'uvolnenie', 'cena', 'zmluva', 'zhoda', 'obhliadka', 'udalost', 'web', 'volat', 'zakaznik', 'navrat', 'todo', 'obchod']));

create or replace function public._dni_text(p int) returns text
language sql immutable as $$
  select case when p = 1 then '1 deň' when p between 2 and 4 then p || ' dni' else p || ' dní' end
$$;

create or replace function public.upozornit_na_obchody() returns integer
language plpgsql security definer set search_path = public as $$
declare r record; v_komu uuid; v_n int := 0; v_dni int; v_text text; v_co text;
begin
  for r in
    select o.id, o.makler_id, o.kancelaria_id, o.nazov, o.kupujuci_meno, o.predavajuci_meno, 'rezervacna' as co, o.rezervacna_do as koniec
      from obchody o
     where o.stav not in ('dokonceny', 'zruseny') and o.rezervacna_do is not null and (o.rezervacna_do - current_date) in (7, 3, 1, 0)
    union all
    select o.id, o.makler_id, o.kancelaria_id, o.nazov, o.kupujuci_meno, o.predavajuci_meno, 'sprostredkovanie', o.sprostredkovanie_do
      from obchody o
     where o.stav not in ('dokonceny', 'zruseny') and o.sprostredkovanie and o.sprostredkovanie_do is not null
       and (o.sprostredkovanie_do - current_date) in (14, 3, 0)
       -- zmluvu pri ponuke pripomína už upozornit_na_zmluvy – nepripomínať dvakrát
       and not exists (select 1 from nehnutelnosti_interne i join nehnutelnosti x on x.id = i.nehnutelnost_id
                        where i.nehnutelnost_id = o.nehnutelnost_id and i.zmluva and i.zmluva_do = o.sprostredkovanie_do
                          and x.stav in ('aktivne', 'rezervovane', 'neaktivne', 'koncept'))
  loop
    v_dni := r.koniec - current_date;
    v_co := case when r.co = 'rezervacna' then 'rezervačná dohoda' else 'dohoda o sprostredkovaní' end;
    v_komu := coalesce((select id from makleri where id = r.makler_id and aktivny),
                       (select id from makleri where rola = 'admin' and aktivny and kancelaria_id = r.kancelaria_id order by vytvorene limit 1));
    if v_komu is null then continue; end if;
    v_text := case when v_dni = 0 then 'Dnes končí ' || v_co || ': '
                   when v_dni = 1 then 'Zajtra končí ' || v_co || ': '
                   else upper(left(v_co, 1)) || substr(v_co, 2) || ' končí o ' || _dni_text(v_dni) || ' (' || to_char(r.koniec, 'DD.MM.YYYY') || '): ' end ||
              left(r.nazov, 90) ||
              case when r.co = 'rezervacna' then coalesce(' · kupujúci ' || r.kupujuci_meno, '') || '. Skontroluj financovanie a termín kúpnej zmluvy, prípadne dohodni predĺženie.'
                   else coalesce(' · predávajúci ' || r.predavajuci_meno, '') || '. Dohodni predĺženie.' end;
    if exists (select 1 from pripomienky where obchod_id = r.id and druh = 'obchod' and vytvorene::date = current_date and poznamka = v_text) then continue; end if;
    insert into pripomienky (makler_id, obchod_id, cas, poznamka, druh, kancelaria_id)
    values (v_komu, r.id, now(), left(v_text, 500), 'obchod', r.kancelaria_id);
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;
revoke execute on function public.upozornit_na_obchody() from public, anon, authenticated;

-- ranná kontrola (8:00 v Bratislave) – zmluvy pri ponukách aj dohody pri obchodoch
create or replace function public._zmluvy_cron() returns void
language plpgsql security definer set search_path = public as $$
begin
  if extract(hour from now() at time zone 'Europe/Bratislava') <> 8 then return; end if;
  perform upozornit_na_zmluvy();
  begin
    perform upozornit_na_obchody();
  exception when others then raise warning 'upozornit_na_obchody: %', sqlerrm;
  end;
end $$;
revoke execute on function public._zmluvy_cron() from public, anon, authenticated;

-- ---------------------------------------------------------------- ciele maklérov
create table if not exists public.obchody_ciele (
  makler_id uuid not null references public.makleri(id) on delete cascade,
  rok int not null check (rok between 2020 and 2100),
  kancelaria_id bigint not null references public.kancelarie(id) on delete cascade,
  provizia numeric check (provizia is null or provizia >= 0),
  obchody int check (obchody is null or obchody between 0 and 10000),
  upravene timestamptz not null default now(),
  primary key (makler_id, rok)
);
create index if not exists obchody_ciele_kancelaria on public.obchody_ciele (kancelaria_id, rok);
alter table public.obchody_ciele enable row level security;
drop policy if exists obchody_ciele_citat on public.obchody_ciele;
create policy obchody_ciele_citat on public.obchody_ciele for select to authenticated
  using (kancelaria_id = (select public.aktivna_kancelaria()) and (select public.ja_aktivny()) and (select public.ma_pristup('nehnutelnosti'))
         and ((select public.ja_admin()) or makler_id = (select auth.uid())));
revoke all on public.obchody_ciele from anon, authenticated;
grant select on public.obchody_ciele to authenticated;

-- p_ciele = [{makler_id, provizia, obchody}] – prázdne hodnoty cieľ zmažú
create or replace function public.ulozit_ciele(p_rok int, p_ciele jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare x jsonb; v_kanc bigint := aktivna_kancelaria(); v_m uuid; v_p numeric; v_o int;
begin
  perform _over_admin();
  if p_rok is null or p_rok < 2020 or p_rok > 2100 then raise exception 'Neplatný rok.'; end if;
  if jsonb_typeof(coalesce(p_ciele, 'null')) <> 'array' or jsonb_array_length(p_ciele) > 200 then raise exception 'Chýbajú ciele.'; end if;
  for x in select * from jsonb_array_elements(p_ciele) loop
    v_m := nullif(x->>'makler_id', '')::uuid;
    if v_m is null or not exists (select 1 from makleri where id = v_m and kancelaria_id = v_kanc) then raise exception 'Maklér nie je z tejto kancelárie.'; end if;
    v_p := nullif(x->>'provizia', '')::numeric; v_o := nullif(x->>'obchody', '')::int;
    if coalesce(v_p, 0) < 0 or coalesce(v_o, 0) < 0 then raise exception 'Cieľ nemôže byť záporný.'; end if;
    if v_p is null and v_o is null then
      delete from obchody_ciele where makler_id = v_m and rok = p_rok;
    else
      insert into obchody_ciele (makler_id, rok, kancelaria_id, provizia, obchody) values (v_m, p_rok, v_kanc, v_p, v_o)
      on conflict (makler_id, rok) do update set provizia = excluded.provizia, obchody = excluded.obchody, kancelaria_id = excluded.kancelaria_id, upravene = now();
    end if;
  end loop;
end $$;
revoke execute on function public.ulozit_ciele(int, jsonb) from public, anon;
grant execute on function public.ulozit_ciele(int, jsonb) to authenticated;
