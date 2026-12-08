-- =====================================================================
-- 193: Školiaci program – lekcie sa odomykajú postupne po úspešnom teste, testy a pokusy sa zaznamenávajú
--  * podrubrika Dokumentov môže byť „postupná“: lekcie (PDF) idú v poradí a za lekciou môže byť test;
--    ďalšia lekcia aj ďalší test sa maklérovi odomkne, až keď má všetky testy pred ňou úspešne za sebou
--  * test: otázky s možnosťami, správnych môže byť 0 až všetky; bod za každú správne posúdenú možnosť
--    (označená správna alebo neoznačená nesprávna); úspech od min_body; časový limit v minútach
--  * správne odpovede sú len v databáze – maklér ich nedostane (tabuľky bez priameho prístupu, otázky
--    sa mu posielajú bez kľúča), hodnotí sa na serveri; obsah testov sa do repozitára nedáva (je verejný)
--  * každý pokus ostane zaznamenaný: kto, kedy, ako dlho, čo označil, body, úspech; admin vidí všetko aj s kľúčom
-- =====================================================================
alter table public.dokumenty_rubriky add column if not exists postupne boolean not null default false;

create table if not exists public.skolenie_testy (
  id bigint generated always as identity primary key,
  kancelaria_id bigint not null references public.kancelarie(id) on delete cascade,
  rubrika_id bigint not null references public.dokumenty_rubriky(id) on delete cascade,
  dokument_id bigint references public.dokumenty(id) on delete set null,   -- test patrí k tejto lekcii (ide hneď za ňou)
  na_konci boolean not null default false,                                   -- záverečný test za všetkými lekciami
  nazov text not null check (length(nazov) between 1 and 160),
  popis text check (popis is null or length(popis) <= 300),
  otazky jsonb not null check (jsonb_typeof(otazky) = 'array' and jsonb_array_length(otazky) between 1 and 100),
  min_body integer not null check (min_body >= 0),
  minuty integer not null default 15 check (minuty between 1 and 240),
  vytvorene timestamptz not null default now(),
  upravene timestamptz not null default now()
);
create index if not exists skolenie_testy_rubrika on public.skolenie_testy (rubrika_id);

create table if not exists public.skolenie_pokusy (
  id bigint generated always as identity primary key,
  test_id bigint not null references public.skolenie_testy(id) on delete cascade,
  kancelaria_id bigint not null references public.kancelarie(id) on delete cascade,
  makler_id uuid not null references public.makleri(id) on delete cascade,
  zaciatok timestamptz not null default now(),
  odovzdane timestamptz,
  odpovede jsonb,                 -- pre každú otázku zoznam označených možností (od 0)
  body integer,
  max_body integer,
  uspech boolean,
  po_case boolean not null default false,
  mobil boolean not null default false
);
create index if not exists skolenie_pokusy_test_makler on public.skolenie_pokusy (test_id, makler_id);

alter table public.skolenie_testy enable row level security;
alter table public.skolenie_pokusy enable row level security;
revoke all on public.skolenie_testy, public.skolenie_pokusy from public, anon, authenticated;

-- ---------------------------------------------------------------- poradie krokov a odomykanie
-- poradie lekcie v podrubrike (0, 1, 2 …)
create or replace function public._skolenie_poz_dok(p_dok bigint) returns numeric
language sql stable security definer set search_path = public as $$
  select count(*)::numeric from dokumenty d join dokumenty d2 on d2.rubrika_id = d.rubrika_id and (d2.poradie, d2.id) < (d.poradie, d.id)
  where d.id = p_dok
$$;
-- poradie testu: hneď za svojou lekciou, záverečný na konci; nezaradený nemá poradie
create or replace function public._skolenie_poz_test(p_dokument bigint, p_na_konci boolean) returns numeric
language sql stable security definer set search_path = public as $$
  select case when p_na_konci then 1000000000::numeric when p_dokument is not null then _skolenie_poz_dok(p_dokument) + 0.5 end
$$;
-- je krok na pozícii (p_poz, p_id) pre makléra odomknutý? = všetky zaradené testy pred ním má úspešne za sebou
-- (lekcia: p_id = 0; test: p_id = jeho id, aby testy za tou istou lekciou išli v poradí)
create or replace function public._skolenie_odomknute(p_rubrika bigint, p_poz numeric, p_id bigint, p_makler uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select not exists (
    select 1 from skolenie_testy t
    where t.rubrika_id = p_rubrika and (t.dokument_id is not null or t.na_konci)
      and (_skolenie_poz_test(t.dokument_id, t.na_konci), t.id) < (p_poz, p_id)
      and not exists (select 1 from skolenie_pokusy p where p.test_id = t.id and p.makler_id = p_makler and p.uspech))
$$;
-- smie maklér otvoriť lekciu? mimo postupnej podrubriky vždy
create or replace function public._skolenie_dok_smie(p_dok bigint, p_makler uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select not r.postupne or _skolenie_odomknute(r.id, _skolenie_poz_dok(d.id), 0, p_makler)
                   from dokumenty d join dokumenty_rubriky r on r.id = d.rubrika_id where d.id = p_dok), false)
$$;
revoke execute on function public._skolenie_poz_dok(bigint), public._skolenie_poz_test(bigint, boolean),
  public._skolenie_odomknute(bigint, numeric, bigint, uuid), public._skolenie_dok_smie(bigint, uuid) from public, anon, authenticated;

-- súbor PDF: maklér len z odomknutej podrubriky a odomknutej lekcie
create or replace function public._dokument_subor(p_name text, p_zapis boolean) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare v_kanc bigint := aktivna_kancelaria();
begin
  if auth.uid() is null or v_kanc is null or coalesce(p_name, '') !~ '^\d{1,18}/[a-z0-9-]{8,64}\.pdf$'
     or split_part(p_name, '/', 1) <> v_kanc::text or not ja_aktivny() then return false; end if;
  if ja_admin() then return true; end if;
  if p_zapis or not smie_dokumenty() then return false; end if;
  return exists (select 1 from dokumenty d join dokumenty_rubriky r on r.id = d.rubrika_id
                 where d.cesta = p_name and d.kancelaria_id = v_kanc and not r.zamknuta and _skolenie_dok_smie(d.id, auth.uid()));
end $$;
revoke execute on function public._dokument_subor(text, boolean) from public, anon;
grant execute on function public._dokument_subor(text, boolean) to authenticated;

-- otvorenie dokumentu – zamknutá podrubrika ani neodomknutá lekcia sa nezapíše
create or replace function public.dokument_citanie_start(p_dokument bigint, p_mobil boolean default false) returns bigint
language plpgsql security definer set search_path = public as $$
declare k bigint := aktivna_kancelaria(); v_id bigint;
begin
  if auth.uid() is null or not ja_aktivny() or not smie_dokumenty() then
    raise exception 'Dokumenty nemáš povolené.' using errcode = '42501';
  end if;
  if not exists (select 1 from dokumenty where id = p_dokument and kancelaria_id = k) then
    raise exception 'Dokument neexistuje.';
  end if;
  if not ja_admin() and exists (select 1 from dokumenty d join dokumenty_rubriky r on r.id = d.rubrika_id
                                where d.id = p_dokument and r.zamknuta) then
    raise exception 'Táto časť Dokumentov je zatiaľ zamknutá.' using errcode = '42501';
  end if;
  if not ja_admin() and not _skolenie_dok_smie(p_dokument, auth.uid()) then
    raise exception 'Túto lekciu si odomkneš po úspešnom teste z predchádzajúcej.' using errcode = '42501';
  end if;
  insert into dokumenty_citanie (dokument_id, kancelaria_id, makler_id, mobil)
    values (p_dokument, k, auth.uid(), coalesce(p_mobil, false)) returning id into v_id;
  return v_id;
end $$;
revoke execute on function public.dokument_citanie_start(bigint, boolean) from public, anon;
grant execute on function public.dokument_citanie_start(bigint, boolean) to authenticated;

-- ---------------------------------------------------------------- stav pre aplikáciu
-- čo má prihlásený v podrubrike odomknuté a ako mu idú testy (admin má odomknuté všetko)
create or replace function public.skolenie_stav(p_rubrika bigint) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare k bigint := aktivna_kancelaria(); u uuid := auth.uid(); v_admin boolean := ja_admin(); r dokumenty_rubriky;
begin
  if u is null or not ja_aktivny() or not smie_dokumenty() then
    raise exception 'Dokumenty nemáš povolené.' using errcode = '42501';
  end if;
  select * into r from dokumenty_rubriky where id = p_rubrika and kancelaria_id = k;
  if not found or (r.zamknuta and not v_admin) then raise exception 'Podrubrika sa nenašla.'; end if;
  return jsonb_build_object(
    'postupne', r.postupne,
    'dokumenty', coalesce((select jsonb_agg(jsonb_build_object('id', d.id,
        'odomknuty', v_admin or not r.postupne or _skolenie_odomknute(r.id, _skolenie_poz_dok(d.id), 0, u)) order by d.poradie, d.id)
      from dokumenty d where d.rubrika_id = r.id), '[]'::jsonb),
    'testy', coalesce((select jsonb_agg(jsonb_build_object(
        'id', t.id, 'nazov', t.nazov, 'popis', t.popis, 'dokument_id', t.dokument_id, 'na_konci', t.na_konci,
        'otazok', jsonb_array_length(t.otazky),
        'max_body', (select coalesce(sum(jsonb_array_length(q->'m')), 0) from jsonb_array_elements(t.otazky) q),
        'min_body', t.min_body, 'minuty', t.minuty,
        'odomknuty', v_admin or _skolenie_odomknute(r.id, _skolenie_poz_test(t.dokument_id, t.na_konci), t.id, u),
        'pokusov', (select count(*) from skolenie_pokusy p where p.test_id = t.id and p.makler_id = u and p.odovzdane is not null),
        'uspech', exists (select 1 from skolenie_pokusy p where p.test_id = t.id and p.makler_id = u and p.uspech),
        'najlepsie', (select max(p.body) from skolenie_pokusy p where p.test_id = t.id and p.makler_id = u and p.odovzdane is not null),
        'posledny', (select jsonb_build_object('body', p.body, 'uspech', p.uspech, 'po_case', p.po_case, 'kedy', p.odovzdane)
                     from skolenie_pokusy p where p.test_id = t.id and p.makler_id = u and p.odovzdane is not null order by p.odovzdane desc, p.id desc limit 1),
        'rozpracovany', (select p.id from skolenie_pokusy p where p.test_id = t.id and p.makler_id = u and p.odovzdane is null
                           and p.zaciatok > now() - make_interval(mins => t.minuty + 1) order by p.zaciatok desc, p.id desc limit 1)
      ) order by t.id) from skolenie_testy t
      where t.rubrika_id = r.id and t.kancelaria_id = k and (v_admin or t.dokument_id is not null or t.na_konci)), '[]'::jsonb));
end $$;

-- začatie testu: vráti otázky BEZ správnych odpovedí; rozpracovaný pokus v čase sa vráti ten istý (obnovenie stránky čas nevynuluje)
create or replace function public.skolenie_test_zacat(p_test bigint, p_mobil boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
declare k bigint := aktivna_kancelaria(); u uuid := auth.uid(); v_admin boolean := ja_admin();
  t skolenie_testy; r dokumenty_rubriky; p skolenie_pokusy;
begin
  if u is null or not ja_aktivny() or not smie_dokumenty() then
    raise exception 'Dokumenty nemáš povolené.' using errcode = '42501';
  end if;
  select * into t from skolenie_testy where id = p_test and kancelaria_id = k;
  if not found then raise exception 'Test sa nenašiel.'; end if;
  select * into r from dokumenty_rubriky where id = t.rubrika_id;
  if not v_admin and (r.zamknuta or (t.dokument_id is null and not t.na_konci)
                      or not _skolenie_odomknute(r.id, _skolenie_poz_test(t.dokument_id, t.na_konci), t.id, u)) then
    raise exception 'Tento test si odomkneš po úspešnom teste z predchádzajúcej lekcie.' using errcode = '42501';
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
    'minuty', t.minuty, 'min_body', t.min_body,
    'otazky', (select jsonb_agg(jsonb_build_object('t', q->>'t',
                 'm', (select jsonb_agg(m->>'t' order by o) from jsonb_array_elements(q->'m') with ordinality b(m, o))) order by n)
               from jsonb_array_elements(t.otazky) with ordinality a(q, n)));
end $$;

-- odovzdanie: hodnotí server; vráti body, úspech a čísla otázok s chybou (nie správne odpovede)
create or replace function public.skolenie_test_odovzdat(p_pokus bigint, p_odpovede jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid := auth.uid(); p skolenie_pokusy; t skolenie_testy; q jsonb; n bigint; m jsonb; o bigint;
  v_oznac jsonb; v_body int := 0; v_max int := 0; v_chyba boolean; v_chybne int[] := '{}'; v_odp jsonb := '[]'::jsonb;
  v_rad jsonb; v_po boolean; v_uspech boolean;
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
  return jsonb_build_object('body', v_body, 'max_body', v_max, 'min_body', t.min_body, 'uspech', v_uspech, 'po_case', v_po,
    'chybne', to_jsonb(v_chybne), 'sekundy', round(extract(epoch from now() - p.zaciatok)));
end $$;

-- prehľad pre administrátora: testy aj s kľúčom a všetky pokusy v podrubrike
create or replace function public.skolenie_vysledky(p_rubrika bigint) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_kanc bigint := _dokumenty_admin();
begin
  return jsonb_build_object(
    'testy', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'nazov', t.nazov, 'dokument_id', t.dokument_id, 'na_konci', t.na_konci,
        'min_body', t.min_body, 'minuty', t.minuty, 'otazky', t.otazky) order by t.id)
      from skolenie_testy t where t.rubrika_id = p_rubrika and t.kancelaria_id = v_kanc), '[]'::jsonb),
    'pokusy', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'test_id', p.test_id, 'makler_id', p.makler_id,
        'zaciatok', p.zaciatok, 'odovzdane', p.odovzdane, 'body', p.body, 'max_body', p.max_body, 'uspech', p.uspech,
        'po_case', p.po_case, 'odpovede', p.odpovede, 'mobil', p.mobil) order by p.zaciatok desc)
      from skolenie_pokusy p join skolenie_testy t on t.id = p.test_id
      where t.rubrika_id = p_rubrika and p.kancelaria_id = v_kanc), '[]'::jsonb));
end $$;

-- zaradenie testu za lekciu (alebo na koniec, alebo nikam = makléri ho nevidia)
create or replace function public.skolenie_test_zaradit(p_test bigint, p_dokument bigint, p_na_konci boolean default false) returns void
language plpgsql security definer set search_path = public as $$
declare v_kanc bigint := _dokumenty_admin(); t skolenie_testy;
begin
  select * into t from skolenie_testy where id = p_test and kancelaria_id = v_kanc;
  if not found then raise exception 'Test sa nenašiel.'; end if;
  if p_dokument is not null and not exists (select 1 from dokumenty where id = p_dokument and rubrika_id = t.rubrika_id and kancelaria_id = v_kanc) then
    raise exception 'Lekcia musí byť v tej istej podrubrike.';
  end if;
  update skolenie_testy set dokument_id = case when coalesce(p_na_konci, false) then null else p_dokument end,
    na_konci = coalesce(p_na_konci, false), upravene = now() where id = t.id;
end $$;

revoke execute on function public.skolenie_stav(bigint), public.skolenie_test_zacat(bigint, boolean),
  public.skolenie_test_odovzdat(bigint, jsonb), public.skolenie_vysledky(bigint), public.skolenie_test_zaradit(bigint, bigint, boolean) from public, anon;
grant execute on function public.skolenie_stav(bigint), public.skolenie_test_zacat(bigint, boolean),
  public.skolenie_test_odovzdat(bigint, jsonb), public.skolenie_vysledky(bigint), public.skolenie_test_zaradit(bigint, bigint, boolean) to authenticated;

-- podrubrika: názov, popis, ikona, zámok, postupné odomykanie (bez kľúča ostane, ako bolo)
create or replace function public.dokumenty_rubrika_ulozit(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_kanc bigint := _dokumenty_admin(); v_id bigint := nullif(p->>'id', '')::bigint;
  v_nazov text := left(nullif(trim(coalesce(p->>'nazov', '')), ''), 120);
  v_popis text := left(nullif(trim(coalesce(p->>'popis', '')), ''), 300);
  v_ikona text := coalesce(nullif(p->>'ikona', ''), 'dokument');
  v_zamk boolean := case when jsonb_typeof(p->'zamknuta') = 'boolean' then (p->>'zamknuta')::boolean end;
  v_post boolean := case when jsonb_typeof(p->'postupne') = 'boolean' then (p->>'postupne')::boolean end;
begin
  if v_nazov is null then raise exception 'Doplň názov podrubriky.' using errcode = '22023'; end if;
  if v_ikona not in ('dokument', 'kniha', 'telefon', 'zmluva', 'skola', 'ziarovka', 'dom', 'paragraf') then v_ikona := 'dokument'; end if;
  if v_id is null then
    if (select count(*) from dokumenty_rubriky where kancelaria_id = v_kanc) >= 100 then raise exception 'Podrubrík je už priveľa (najviac 100).'; end if;
    insert into dokumenty_rubriky (kancelaria_id, nazov, popis, ikona, poradie, vytvoril, zamknuta, postupne)
    values (v_kanc, v_nazov, v_popis, v_ikona, coalesce((select max(poradie) + 1 from dokumenty_rubriky where kancelaria_id = v_kanc), 1), auth.uid(),
            coalesce(v_zamk, false), coalesce(v_post, false))
    returning id into v_id;
  else
    update dokumenty_rubriky set nazov = v_nazov, popis = v_popis, ikona = v_ikona, zamknuta = coalesce(v_zamk, zamknuta),
      postupne = coalesce(v_post, postupne), upravene = now()
     where id = v_id and kancelaria_id = v_kanc;
    if not found then raise exception 'Podrubrika sa nenašla.'; end if;
  end if;
  return v_id;
end $$;
revoke execute on function public.dokumenty_rubrika_ulozit(jsonb) from public, anon;
grant execute on function public.dokumenty_rubrika_ulozit(jsonb) to authenticated;

-- Alpha Reality: Školiaci program ide postupne (otázky testov sa vkladajú priamo do databázy, nie sem)
update public.dokumenty_rubriky set postupne = true where kancelaria_id = 1 and nazov = 'Školiaci program' and not postupne;
