-- =====================================================================
-- 195: Povinné školenie (14. 12. 2026) a dokumenty zavreté počas testu
-- Používateľ: „počas testovania sa nebude ani v druhom okne zapnúť manuál“ a „vyskakovacie okno s povinným
-- školením AML – kým ho nespravia, nemôžu pokračovať v Týpkovi; po skončení dajú Prečítal som si a vyskočí
-- im povinný test, ktorý musia spraviť na 90 %“.
--  * kým má maklér rozpracovaný test (začatý, neodovzdaný, v čase), databáza mu nevydá žiadne PDF z Dokumentov
--    a nezapíše otvorenie – v žiadnom okne ani zariadení (platí pre všetky testy, aj pre administrátora)
--  * administrátor môže test (zaradený za lekciou) určiť ako povinný pre vybraných maklérov: aplikácia ich
--    nepustí ďalej, kým lekciu neprečítajú až po poslednú stranu, nepotvrdia „Prečítal som si“ a test nezložia
--  * „Prečítal som si“ databáza prijme, len ak je zapísané čítanie lekcie až po poslednú stranu (od priradenia,
--    po neúspešnom teste odznova) – test sa dá začať až potom; po neúspechu sa treba k lekcii vrátiť
--  * povinná lekcia sa priradenému maklérovi otvorí aj v zamknutej podrubrike a aj bez práva Dokumenty
-- =====================================================================

-- ---------------------------------------------------------------- rozpracovaný test
-- názov testu, ktorý má maklér práve rozpracovaný (null = žiadny)
create or replace function public._skolenie_bezi(p_makler uuid) returns text
language sql stable security definer set search_path = public as $$
  select t.nazov from skolenie_pokusy p join skolenie_testy t on t.id = p.test_id
  where p.makler_id = p_makler and p.odovzdane is null and p.zaciatok > now() - make_interval(mins => t.minuty + 1)
  order by p.zaciatok desc, p.id desc limit 1
$$;
revoke execute on function public._skolenie_bezi(uuid) from public, anon, authenticated;

-- pre aplikáciu: má prihlásený práve rozpracovaný test? (otvorená čítačka sa vtedy zavrie)
create or replace function public.dokumenty_test_bezi() returns text
language sql stable security definer set search_path = public as $$
  select case when auth.uid() is null then null else _skolenie_bezi(auth.uid()) end
$$;
revoke execute on function public.dokumenty_test_bezi() from public, anon;
grant execute on function public.dokumenty_test_bezi() to authenticated;

-- ---------------------------------------------------------------- povinné školenie
create table if not exists public.skolenie_povinne (
  id bigint generated always as identity primary key,
  kancelaria_id bigint not null references public.kancelarie(id) on delete cascade,
  test_id bigint not null references public.skolenie_testy(id) on delete cascade,
  makler_id uuid not null references public.makleri(id) on delete cascade,
  priradene timestamptz not null default now(),
  priradil uuid references public.makleri(id) on delete set null,
  cital_od timestamptz not null default now(),   -- čítanie lekcie sa počíta od tohto času (priradenie, posledný neúspech)
  precital timestamptz,                          -- potvrdil „Prečítal som si“ (po neúspešnom teste sa vynuluje)
  splnene timestamptz,                           -- úspešný test po priradení
  unique (test_id, makler_id)
);
create index if not exists skolenie_povinne_makler on public.skolenie_povinne (makler_id) where splnene is null;
alter table public.skolenie_povinne enable row level security;
revoke all on public.skolenie_povinne from public, anon, authenticated;

-- je dokument povinnou lekciou, ktorú má maklér ešte nesplnenú?
create or replace function public._skolenie_povinny_dok(p_dok bigint, p_makler uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from skolenie_povinne pv join skolenie_testy t on t.id = pv.test_id
                 where t.dokument_id = p_dok and pv.makler_id = p_makler and pv.splnene is null)
$$;
revoke execute on function public._skolenie_povinny_dok(bigint, uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------- súbor PDF
-- počas testu nič; povinná lekcia aj zo zamknutej podrubriky a bez práva Dokumenty
create or replace function public._dokument_subor(p_name text, p_zapis boolean) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare v_kanc bigint := aktivna_kancelaria();
begin
  if auth.uid() is null or v_kanc is null or coalesce(p_name, '') !~ '^\d{1,18}/[a-z0-9-]{8,64}\.pdf$'
     or split_part(p_name, '/', 1) <> v_kanc::text or not ja_aktivny() then return false; end if;
  if not p_zapis and _skolenie_bezi(auth.uid()) is not null then return false; end if;
  if ja_admin() then return true; end if;
  if p_zapis then return false; end if;
  if exists (select 1 from dokumenty d where d.cesta = p_name and d.kancelaria_id = v_kanc and _skolenie_povinny_dok(d.id, auth.uid())) then
    return true;
  end if;
  if not smie_dokumenty() then return false; end if;
  return exists (select 1 from dokumenty d join dokumenty_rubriky r on r.id = d.rubrika_id
                 where d.cesta = p_name and d.kancelaria_id = v_kanc and not r.zamknuta and _skolenie_dok_smie(d.id, auth.uid()));
end $$;
revoke execute on function public._dokument_subor(text, boolean) from public, anon;
grant execute on function public._dokument_subor(text, boolean) to authenticated;

-- otvorenie dokumentu – počas testu nie (kód TYTST, aplikácia podľa neho zavrie čítačku)
create or replace function public.dokument_citanie_start(p_dokument bigint, p_mobil boolean default false) returns bigint
language plpgsql security definer set search_path = public as $$
declare k bigint := aktivna_kancelaria(); v_id bigint; v_test text; v_pov boolean;
begin
  if auth.uid() is null or not ja_aktivny() then
    raise exception 'Dokumenty nemáš povolené.' using errcode = '42501';
  end if;
  if not exists (select 1 from dokumenty where id = p_dokument and kancelaria_id = k) then
    raise exception 'Dokument neexistuje.';
  end if;
  v_pov := _skolenie_povinny_dok(p_dokument, auth.uid());
  if not v_pov and not smie_dokumenty() then
    raise exception 'Dokumenty nemáš povolené.' using errcode = '42501';
  end if;
  v_test := _skolenie_bezi(auth.uid());
  if v_test is not null then
    raise exception 'Počas testu „%“ sa dokumenty nedajú otvoriť. Najprv test odovzdaj – potom si ich môžeš znova prečítať.', v_test
      using errcode = 'TYTST';
  end if;
  if not ja_admin() and not v_pov and exists (select 1 from dokumenty d join dokumenty_rubriky r on r.id = d.rubrika_id
                                              where d.id = p_dokument and r.zamknuta) then
    raise exception 'Táto časť Dokumentov je zatiaľ zamknutá.' using errcode = '42501';
  end if;
  if not ja_admin() and not v_pov and not _skolenie_dok_smie(p_dokument, auth.uid()) then
    raise exception 'Túto lekciu si odomkneš po úspešnom teste z predchádzajúcej.' using errcode = '42501';
  end if;
  insert into dokumenty_citanie (dokument_id, kancelaria_id, makler_id, mobil)
    values (p_dokument, k, auth.uid(), coalesce(p_mobil, false)) returning id into v_id;
  return v_id;
end $$;
revoke execute on function public.dokument_citanie_start(bigint, boolean) from public, anon;
grant execute on function public.dokument_citanie_start(bigint, boolean) to authenticated;

-- ---------------------------------------------------------------- test
-- začatie: povinný test aj zo zamknutej podrubriky, ale až po potvrdení „Prečítal som si“
create or replace function public.skolenie_test_zacat(p_test bigint, p_mobil boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
declare k bigint := aktivna_kancelaria(); u uuid := auth.uid(); v_admin boolean := ja_admin();
  t skolenie_testy; r dokumenty_rubriky; p skolenie_pokusy; pv skolenie_povinne;
begin
  if u is null or not ja_aktivny() then
    raise exception 'Dokumenty nemáš povolené.' using errcode = '42501';
  end if;
  select * into t from skolenie_testy where id = p_test and kancelaria_id = k;
  if not found then raise exception 'Test sa nenašiel.'; end if;
  select * into pv from skolenie_povinne where test_id = t.id and makler_id = u and splnene is null;
  if found then
    if pv.precital is null then
      raise exception 'Najprv si prečítaj lekciu až po poslednú stranu a potvrď „Prečítal som si“.' using errcode = '42501';
    end if;
  else
    if not smie_dokumenty() then raise exception 'Dokumenty nemáš povolené.' using errcode = '42501'; end if;
    select * into r from dokumenty_rubriky where id = t.rubrika_id;
    if not v_admin and (r.zamknuta or (t.dokument_id is null and not t.na_konci)
                        or not _skolenie_odomknute(r.id, _skolenie_poz_test(t.dokument_id, t.na_konci), t.id, u)) then
      raise exception 'Tento test si odomkneš po úspešnom teste z predchádzajúcej lekcie.' using errcode = '42501';
    end if;
  end if;
  select * into p from skolenie_pokusy where test_id = t.id and makler_id = u and odovzdane is null
     and zaciatok > now() - make_interval(mins => t.minuty + 1) order by zaciatok desc, id desc limit 1;
  if not found then
    if (select count(*) from skolenie_pokusy where makler_id = u and zaciatok > now() - interval '1 day') >= 30 then
      raise exception 'Dnes už bolo pokusov o test priveľa. Skús to zajtra.';
    end if;
    insert into skolenie_pokusy (test_id, kancelaria_id, makler_id, mobil) values (t.id, k, u, coalesce(p_mobil, false)) returning * into p;
  end if;
  return jsonb_build_object('pokus', p.id, 'test', t.id, 'nazov', t.nazov, 'zaciatok', p.zaciatok, 'teraz', now(),
    'minuty', t.minuty, 'min_body', t.min_body, 'povinny', pv.id is not null,
    'otazky', (select jsonb_agg(jsonb_build_object('t', q->>'t',
                 'm', (select jsonb_agg(m->>'t' order by o) from jsonb_array_elements(q->'m') with ordinality b(m, o))) order by n)
               from jsonb_array_elements(t.otazky) with ordinality a(q, n)));
end $$;

-- odovzdanie: hodnotí server; pri povinnom teste úspech splní školenie, neúspech vráti makléra k lekcii
create or replace function public.skolenie_test_odovzdat(p_pokus bigint, p_odpovede jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid := auth.uid(); p skolenie_pokusy; t skolenie_testy; q jsonb; n bigint; m jsonb; o bigint;
  v_oznac jsonb; v_body int := 0; v_max int := 0; v_chyba boolean; v_chybne int[] := '{}'; v_odp jsonb := '[]'::jsonb;
  v_rad jsonb; v_po boolean; v_uspech boolean; v_pov boolean := false;
begin
  if u is null or not ja_aktivny() then raise exception 'Nie si prihlásený.' using errcode = '42501'; end if;
  select * into p from skolenie_pokusy where id = p_pokus and makler_id = u for update;
  if not found then raise exception 'Pokus sa nenašiel.'; end if;
  if p.odovzdane is not null then raise exception 'Tento test už je odovzdaný.'; end if;
  select * into t from skolenie_testy where id = p.test_id;
  for q, n in select a.q, a.n from jsonb_array_elements(t.otazky) with ordinality a(q, n) loop
    v_oznac := case when jsonb_typeof(p_odpovede) = 'array' and jsonb_typeof(p_odpovede -> (n - 1)::int) = 'array'
                    then p_odpovede -> (n - 1)::int else '[]'::jsonb end;
    v_chyba := false; v_rad := '[]'::jsonb;
    for m, o in select b.m, b.o from jsonb_array_elements(q->'m') with ordinality b(m, o) loop
      v_max := v_max + 1;
      if v_oznac @> to_jsonb(o - 1) then v_rad := v_rad || to_jsonb(o - 1); end if;
      if coalesce((m->>'ok')::boolean, false) = (v_oznac @> to_jsonb(o - 1)) then v_body := v_body + 1; else v_chyba := true; end if;
    end loop;
    if v_chyba then v_chybne := v_chybne || n::int; end if;
    v_odp := v_odp || jsonb_build_array(v_rad);
  end loop;
  v_po := now() > p.zaciatok + make_interval(mins => t.minuty) + interval '1 minute';
  v_uspech := v_body >= t.min_body and not v_po;
  update skolenie_pokusy set odovzdane = now(), odpovede = v_odp, body = v_body, max_body = v_max, uspech = v_uspech, po_case = v_po
   where id = p.id;
  if v_uspech then
    update skolenie_povinne set splnene = now() where test_id = t.id and makler_id = u and splnene is null and p.zaciatok >= priradene;
  else
    update skolenie_povinne set precital = null, cital_od = now() where test_id = t.id and makler_id = u and splnene is null;
  end if;
  v_pov := found;
  return jsonb_build_object('body', v_body, 'max_body', v_max, 'min_body', t.min_body, 'uspech', v_uspech, 'po_case', v_po,
    'chybne', to_jsonb(v_chybne), 'sekundy', round(extract(epoch from now() - p.zaciatok)), 'povinny', v_pov);
end $$;

-- ---------------------------------------------------------------- pre makléra
-- nesplnené povinné školenia prihláseného: test, lekcia, či potvrdil prečítanie, kam došiel v lekcii, rozpracovaný test
create or replace function public.skolenie_povinne_moje() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare u uuid := auth.uid(); k bigint := aktivna_kancelaria();
begin
  if u is null or not ja_aktivny() then return '[]'::jsonb; end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', pv.id, 'test_id', t.id, 'nazov', t.nazov, 'popis', t.popis, 'minuty', t.minuty, 'min_body', t.min_body,
      'otazok', jsonb_array_length(t.otazky),
      'max_body', (select coalesce(sum(jsonb_array_length(q->'m')), 0) from jsonb_array_elements(t.otazky) q),
      'priradene', pv.priradene, 'precital', pv.precital,
      'dokument', jsonb_build_object('id', d.id, 'rubrika_id', d.rubrika_id, 'nazov', d.nazov, 'popis', d.popis, 'cesta', d.cesta,
                                     'strany', d.strany, 'velkost', d.velkost, 'poradie', d.poradie, 'nahrane', d.nahrane, 'kancelaria_id', d.kancelaria_id),
      'precitane_po', (select max(c.max_strana) from dokumenty_citanie c where c.dokument_id = d.id and c.makler_id = u and c.zaciatok >= pv.cital_od),
      'rozpracovany', (select p.id from skolenie_pokusy p where p.test_id = t.id and p.makler_id = u and p.odovzdane is null
                         and p.zaciatok > now() - make_interval(mins => t.minuty + 1) order by p.zaciatok desc limit 1)
    ) order by pv.priradene, pv.id)
    from skolenie_povinne pv join skolenie_testy t on t.id = pv.test_id join dokumenty d on d.id = t.dokument_id
    where pv.makler_id = u and pv.kancelaria_id = k and pv.splnene is null), '[]'::jsonb);
end $$;

-- „Prečítal som si“ – prijme sa len po prečítaní lekcie až po poslednú stranu (od priradenia / posledného neúspechu)
create or replace function public.skolenie_povinne_precital(p_test bigint) returns void
language plpgsql security definer set search_path = public as $$
declare u uuid := auth.uid(); pv skolenie_povinne; t skolenie_testy;
begin
  if u is null or not ja_aktivny() then raise exception 'Nie si prihlásený.' using errcode = '42501'; end if;
  select * into pv from skolenie_povinne where test_id = p_test and makler_id = u and splnene is null for update;
  if not found then raise exception 'Toto školenie nemáš povinné.'; end if;
  if pv.precital is not null then return; end if;
  select * into t from skolenie_testy where id = pv.test_id;
  if not exists (select 1 from dokumenty_citanie c join dokumenty d on d.id = c.dokument_id
                 where c.dokument_id = t.dokument_id and c.makler_id = u and c.zaciatok >= pv.cital_od
                   and c.max_strana >= greatest(coalesce(d.strany, 1), 1)) then
    raise exception 'Najprv si lekciu prečítaj až po poslednú stranu.' using errcode = '42501';
  end if;
  update skolenie_povinne set precital = now() where id = pv.id;
end $$;

-- ---------------------------------------------------------------- pre administrátora
-- kto má test povinný a ako mu to ide
create or replace function public.skolenie_povinne_prehlad(p_test bigint) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_kanc bigint := _dokumenty_admin();
begin
  if not exists (select 1 from skolenie_testy where id = p_test and kancelaria_id = v_kanc) then raise exception 'Test sa nenašiel.'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('makler_id', pv.makler_id, 'priradene', pv.priradene, 'precital', pv.precital,
      'splnene', pv.splnene,
      'pokusov', (select count(*) from skolenie_pokusy p where p.test_id = pv.test_id and p.makler_id = pv.makler_id and p.odovzdane is not null and p.zaciatok >= pv.priradene),
      'najlepsie', (select max(p.body) from skolenie_pokusy p where p.test_id = pv.test_id and p.makler_id = pv.makler_id and p.odovzdane is not null and p.zaciatok >= pv.priradene),
      'precitane_po', (select max(c.max_strana) from dokumenty_citanie c join skolenie_testy t on t.id = pv.test_id
                       where c.dokument_id = t.dokument_id and c.makler_id = pv.makler_id and c.zaciatok >= pv.cital_od)
    ) order by pv.priradene) from skolenie_povinne pv where pv.test_id = p_test and pv.kancelaria_id = v_kanc), '[]'::jsonb);
end $$;

-- určiť test ako povinný pre makléra (splneného pošle na školenie znova)
create or replace function public.skolenie_povinne_priradit(p_test bigint, p_makler uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_kanc bigint := _dokumenty_admin(); t skolenie_testy;
begin
  select * into t from skolenie_testy where id = p_test and kancelaria_id = v_kanc;
  if not found then raise exception 'Test sa nenašiel.'; end if;
  if t.dokument_id is null then raise exception 'Test najprv zaraď za lekciu, ktorú si má maklér prečítať.' using errcode = '22023'; end if;
  if not exists (select 1 from makleri where id = p_makler and kancelaria_id = v_kanc and aktivny) then
    raise exception 'Maklér sa nenašiel.';
  end if;
  insert into skolenie_povinne (kancelaria_id, test_id, makler_id, priradil) values (v_kanc, t.id, p_makler, auth.uid())
  on conflict (test_id, makler_id) do update set priradene = now(), cital_od = now(), precital = null, splnene = null, priradil = auth.uid()
   where skolenie_povinne.splnene is not null;
end $$;

-- zrušiť povinnosť (pokusy ostávajú zaznamenané)
create or replace function public.skolenie_povinne_zrusit(p_test bigint, p_makler uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_kanc bigint := _dokumenty_admin();
begin
  delete from skolenie_povinne where test_id = p_test and makler_id = p_makler and kancelaria_id = v_kanc;
end $$;

revoke execute on function public.skolenie_test_zacat(bigint, boolean), public.skolenie_test_odovzdat(bigint, jsonb),
  public.skolenie_povinne_moje(), public.skolenie_povinne_precital(bigint), public.skolenie_povinne_prehlad(bigint),
  public.skolenie_povinne_priradit(bigint, uuid), public.skolenie_povinne_zrusit(bigint, uuid) from public, anon;
grant execute on function public.skolenie_test_zacat(bigint, boolean), public.skolenie_test_odovzdat(bigint, jsonb),
  public.skolenie_povinne_moje(), public.skolenie_povinne_precital(bigint), public.skolenie_povinne_prehlad(bigint),
  public.skolenie_povinne_priradit(bigint, uuid), public.skolenie_povinne_zrusit(bigint, uuid) to authenticated;
