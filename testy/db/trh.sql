-- Databázový test: prehľad trhu – doba na trhu, nové a zmiznuté, medián ceny za m², zlacnené, byt zverejnený znova, práva.
\set ON_ERROR_STOP on
-- okres Levoča sa „sleduje“ od 1. 6. (prvé načítanie); vymyslené byty
update inzeraty set okres = 'Spišská Nová Ves' where okres = 'Levoča';
insert into inzeraty (id, portal, nazov, typ, izby, cena, plocha, okres, obec, predajca_typ, publikovane, prvy_krat, naposledy, aktivny, historia_cien)
values
  -- pri prvom načítaní už bol na portáli, bez dátumu z portálu → doba „aspoň“
  ('t:stary', 'bazos', 'Starý byt', 'byt', 3, 99000, 70, 'Levoča', 'Levoča', 'sukromny', null, (current_date - 180)::timestamptz, now(), true, jsonb_build_array(jsonb_build_array(to_char(current_date - 180, 'YYYY-MM-DD'), 99000))),
  -- pri prvom načítaní, ale s dátumom z portálu → istý začiatok
  ('t:portal', 'reality', 'Byt s dátumom', 'byt', 2, 80000, 50, 'Levoča', 'Levoča', 'rk', current_date - 200, (current_date - 180)::timestamptz, (current_date - 100)::timestamptz, false, '[]'),
  -- nový, predal sa (zmizol) po 40 dňoch, raz zlacnel
  ('t:predany', 'bazos', 'Predaný byt', 'byt', 2, 90000, 60, 'Levoča', 'Levoča', 'sukromny', null, (current_date - 70)::timestamptz, (current_date - 30)::timestamptz, false,
     jsonb_build_array(jsonb_build_array(to_char(current_date - 70, 'YYYY-MM-DD'), 95000), jsonb_build_array(to_char(current_date - 50, 'YYYY-MM-DD'), 90000))),
  -- nový, stále na trhu, dvakrát zlacnel
  ('t:lacnie', 'bazos', 'Zlacnený byt', 'byt', 3, 100000, 80, 'Levoča', 'Levoča', 'sukromny', null, (current_date - 120)::timestamptz, now(), true,
     jsonb_build_array(jsonb_build_array(to_char(current_date - 120, 'YYYY-MM-DD'), 120000), jsonb_build_array(to_char(current_date - 60, 'YYYY-MM-DD'), 110000), jsonb_build_array(to_char(current_date - 5, 'YYYY-MM-DD'), 100000))),
  -- ten istý byt zverejnený znova: predošlý inzerát zmizol pred 10 dňami po 50 dňoch
  ('t:predtym', 'bazos', 'Byt znova', 'byt', 1, 70000, 35, 'Levoča', 'Levoča', 'sukromny', null, (current_date - 60)::timestamptz, (current_date - 10)::timestamptz, false, '[]'),
  ('t:znova', 'bazos', 'Byt znova', 'byt', 1, 69000, 35, 'Levoča', 'Levoča', 'sukromny', null, (current_date - 8)::timestamptz, now(), true, '[]'),
  -- dom sa do bytov neráta
  ('t:dom', 'bazos', 'Dom', 'dom', 5, 200000, 150, 'Levoča', 'Levoča', 'sukromny', null, (current_date - 20)::timestamptz, now(), true, '[]');
insert into inzeraty_predtym (inzerat_id, zhody) values ('t:znova', jsonb_build_array(jsonb_build_object('id', 't:predtym', 'od', (current_date - 60)::timestamptz, 'do', (current_date - 10)::timestamptz, 'fotiek', 3)));

begin;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', true);
do $$ declare r jsonb; t jsonb; m jsonb; n jsonb; i jsonb;
begin
  begin perform trh_prehlad('Poprad', 'byt', null); assert false, 'cudzí okres'; exception when raise_exception then null; end;
  begin perform trh_prehlad('Levoča', 'hrad', null); assert false, 'zlý druh'; exception when raise_exception then null; end;
  r := trh_prehlad('Levoča', 'byt', null);
  assert (r ->> 'od')::date = current_date - 180, 'sledované od prvého načítania';
  t := r -> 'teraz';
  assert (t ->> 'na_trhu')::int = 3, 'na trhu 3 byty: ' || (t ->> 'na_trhu');
  assert (t ->> 'sukromni')::int = 3, 'súkromní';
  assert (t ->> 'znova')::int = 1, 'jeden zverejnený znova';
  -- doba na trhu aktívnych (istých): zlacnený 120 dní, znova 60 dní (od prvého inzerátu) → medián 90
  assert (t ->> 'dni_na_trhu')::int = 90, 'medián doby aktívnych: ' || (t ->> 'dni_na_trhu');
  -- zmiznuté za 90 dní: predaný (40) a predtym (50) → 45
  assert (t ->> 'doba_90')::int = 45 and (t ->> 'doba_90_n')::int = 2, 'medián doby zmiznutých: ' || (t ->> 'doba_90');
  -- medián €/m² teraz: 99000/70=1414, 100000/80=1250, 69000/35=1971 → 1414
  assert (t ->> 'cena_m2')::int = 1414, 'medián €/m²: ' || (t ->> 'cena_m2');
  -- najdlhšie na trhu: súkromní, aktívni; starý „aspoň“, zlacnený 2×
  n := r -> 'najdlhsie';
  assert jsonb_array_length(n) = 3, 'najdlhšie 3';
  assert n -> 0 ->> 'id' = 't:stary' and not (n -> 0 ->> 'isty')::boolean, 'najdlhšie: starý byt, začiatok nie je istý';
  assert (select x ->> 'zlacnel' from jsonb_array_elements(n) x where x ->> 'id' = 't:lacnie') = '2', 'zlacnel 2×';
  assert (select (x ->> 'zmena_pct')::numeric from jsonb_array_elements(n) x where x ->> 'id' = 't:lacnie') = -16.7, 'o 16,7 %';
  assert (select (x ->> 'dni')::int from jsonb_array_elements(n) x where x ->> 'id' = 't:znova') = 60, 'znova: počíta sa od prvého inzerátu';
  assert r -> 'zlacnene' -> 0 ->> 'id' = 't:lacnie', 'najviac zlacnený';
  -- mesiace: posledný mesiac, nové a zmiznuté
  assert jsonb_array_length(r -> 'mesiace') between 6 and 7, 'mesiace od začiatku sledovania';
  assert (r -> 'mesiace' -> 0 ->> 'neuplny')::boolean, 'prvý mesiac neúplný';
  select sum((x ->> 'nove')::int) into i from jsonb_array_elements(r -> 'mesiace') x;
  assert i::text::int = 4, 'nové spolu (bez starého bez dátumu, s bytom s dátumom pred sledovaním mimo): ' || i::text;
  select sum((x ->> 'zmiznute')::int) into i from jsonb_array_elements(r -> 'mesiace') x;
  assert i::text::int = 3, 'zmiznuté spolu: ' || i::text;
  -- izby
  assert jsonb_array_length(r -> 'izby_prehlad') = 3, 'byty podľa izieb';
  -- filter izieb a domy
  r := trh_prehlad('Levoča', 'byt', 3);
  assert (r -> 'teraz' ->> 'na_trhu')::int = 2, '3-izbové';
  r := trh_prehlad('Levoča', 'dom', null);
  assert (r -> 'teraz' ->> 'na_trhu')::int = 1, 'domy';
end $$;
commit;

-- bez skenera nič
update makleri set pristup = array_remove(pristup, 'inzeraty') where id = '33333333-3333-3333-3333-333333333333';
begin;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', true);
do $$ begin begin perform trh_prehlad('Levoča', 'byt', null); assert false, 'bez skenera'; exception when insufficient_privilege then null; end; end $$;
commit;

-- pripomienka 1. dňa: administrátorovi, raz; vypnutá sa nepošle
do $$ begin
  assert _trh_mesiac_cron() = 1, 'pripomienka administrátorovi';
  assert _trh_mesiac_cron() = 0, 'druhýkrát nie';
  assert (select count(*) from pripomienky where poznamka like '📊 Prehľad trhu za %') = 1, 'jedna pripomienka';
end $$;
select 'trh: OK';
