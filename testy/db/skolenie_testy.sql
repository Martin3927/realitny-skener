-- Školiaci program (migrácia 193): lekcie sa odomykajú postupne po úspešnom teste, hodnotí server, pokusy ostávajú.
-- Otázky sú vymyslené – skutočné testy sú len v produkčnej databáze.
\set ON_ERROR_STOP on
select set_config('test.rub', (select id::text from dokumenty_rubriky where kancelaria_id = 1 and nazov = 'Školiaci program'), false);
update dokumenty_rubriky set zamknuta = false where nazov = 'Školiaci program';   -- odomknutá pre maklérov, postupná ostáva

insert into dokumenty (id, kancelaria_id, rubrika_id, nazov, cesta, velkost, strany, poradie) overriding system value values
  (9601, 1, current_setting('test.rub')::bigint, 'Úvod',     '1/skol-test-0001.pdf', 1000, 5, 1),
  (9602, 1, current_setting('test.rub')::bigint, 'Lekcia 1', '1/skol-test-0002.pdf', 1000, 7, 2),
  (9603, 1, current_setting('test.rub')::bigint, 'Lekcia 2', '1/skol-test-0003.pdf', 1000, 9, 3),
  (9604, 1, current_setting('test.rub')::bigint, 'Lekcia 3', '1/skol-test-0004.pdf', 1000, 9, 4),
  (9605, 1, (select id from dokumenty_rubriky where nazov like 'Manuál Týpka%'), 'Návod', '1/skol-test-0005.pdf', 1000, 3, 1);
-- test 1 za lekciou 1 (2 otázky × 3 možnosti = 6 bodov, úspech od 5), test 2 za lekciou 2, nezaradený test, záverečný
insert into skolenie_testy (id, kancelaria_id, rubrika_id, dokument_id, na_konci, nazov, otazky, min_body, minuty) overriding system value values
  (9701, 1, current_setting('test.rub')::bigint, 9602, false, 'Test č. 1',
   '[{"t":"Q1","m":[{"t":"a","ok":true},{"t":"b","ok":false},{"t":"c","ok":true}]},{"t":"Q2","m":[{"t":"a","ok":false},{"t":"b","ok":false},{"t":"c","ok":false}]}]', 5, 15),
  (9702, 1, current_setting('test.rub')::bigint, 9603, false, 'Test č. 2',
   '[{"t":"R1","m":[{"t":"a","ok":true},{"t":"b","ok":true},{"t":"c","ok":true}]}]', 3, 15),
  (9703, 1, current_setting('test.rub')::bigint, null, false, 'Rozpracovaný test',
   '[{"t":"S1","m":[{"t":"a","ok":true}]}]', 1, 15),
  (9704, 1, current_setting('test.rub')::bigint, null, true, 'Záverečný test',
   '[{"t":"Z1","m":[{"t":"a","ok":true},{"t":"b","ok":false}]}]', 2, 15);

-- tabuľky nie sú priamo prístupné
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
do $$ begin
  begin perform 1 from skolenie_testy; assert false, 'maklér číta tabuľku testov (aj s kľúčom)';
  exception when insufficient_privilege then null; end;
  begin perform 1 from skolenie_pokusy; assert false, 'maklér číta tabuľku pokusov';
  exception when insufficient_privilege then null; end;
  begin perform _skolenie_odomknute(1, 0, 0, '22222222-2222-2222-2222-222222222222'); assert false, 'pomocná funkcia je verejná';
  exception when insufficient_privilege then null; end;
end $$;

-- 1) začiatok: Úvod a Lekcia 1 otvorené, Test 1 odomknutý, Lekcia 2 a ďalej zamknuté; nezaradený test maklér nevidí
do $$
declare s jsonb := skolenie_stav(current_setting('test.rub')::bigint);
begin
  assert (s->>'postupne')::boolean, 'Školiaci program nie je postupný';
  assert (select string_agg((x->>'odomknuty'), ',' order by n) from jsonb_array_elements(s->'dokumenty') with ordinality a(x, n)) = 'true,true,false,false', 'odomknutie lekcií na začiatku: ' || (s->'dokumenty')::text;
  assert (select count(*) from jsonb_array_elements(s->'testy')) = 3, 'maklér vidí nezaradený test';
  assert (select (x->>'odomknuty')::boolean from jsonb_array_elements(s->'testy') x where (x->>'id')::int = 9701), 'test 1 nie je odomknutý';
  assert not (select (x->>'odomknuty')::boolean from jsonb_array_elements(s->'testy') x where (x->>'id')::int = 9702), 'test 2 je odomknutý';
  assert not (select (x->>'odomknuty')::boolean from jsonb_array_elements(s->'testy') x where (x->>'id')::int = 9704), 'záverečný je odomknutý';
  assert (select (x->>'max_body')::int from jsonb_array_elements(s->'testy') x where (x->>'id')::int = 9701) = 6, 'max body testu 1';
  assert _dokument_subor('1/skol-test-0002.pdf', false), 'lekcia 1 sa neotvorí';
  assert not _dokument_subor('1/skol-test-0003.pdf', false), 'lekcia 2 sa otvorí pred testom';
  begin perform dokument_citanie_start(9603, false); assert false, 'zamknutá lekcia sa zapísala ako čítaná';
  exception when insufficient_privilege then null; end;
  begin perform skolenie_test_zacat(9702, false); assert false, 'zamknutý test sa dal začať';
  exception when insufficient_privilege then null; end;
  begin perform skolenie_test_zacat(9703, false); assert false, 'nezaradený test sa dal začať';
  exception when insufficient_privilege then null; end;
end $$;

-- 2) test 1: otázky bez kľúča, rovnaký pokus pri opätovnom začatí, neúspech 4/6, chybné otázky 1 a 2
do $$
declare z jsonb := skolenie_test_zacat(9701, true); z2 jsonb; v jsonb;
begin
  assert z::text not like '%"ok"%', 'otázky prišli aj s kľúčom';
  assert z->'otazky'->0->>'t' = 'Q1' and jsonb_array_length(z->'otazky'->0->'m') = 3 and z->'otazky'->0->'m'->>1 = 'b', 'tvar otázok';
  z2 := skolenie_test_zacat(9701, true);
  assert z->>'pokus' = z2->>'pokus' and z->>'zaciatok' = z2->>'zaciatok', 'opätovné začatie vynulovalo čas';
  -- Q1: označí len a (c chýba) → 2 body; Q2: označí b → 2 body; spolu 4 z 6
  v := skolenie_test_odovzdat((z->>'pokus')::bigint, '[[0],[1]]');
  assert (v->>'body')::int = 4 and (v->>'max_body')::int = 6 and not (v->>'uspech')::boolean, 'hodnotenie neúspechu: ' || v::text;
  assert v->'chybne' = '[1,2]'::jsonb, 'chybné otázky: ' || (v->'chybne')::text;
  assert v::text not like '%"ok"%', 'výsledok prezradil kľúč';
  begin perform skolenie_test_odovzdat((z->>'pokus')::bigint, '[[0,2],[]]'); assert false, 'odovzdaný test sa dal odovzdať znova';
  exception when raise_exception then null; end;
  assert not _dokument_subor('1/skol-test-0003.pdf', false), 'po neúspechu sa lekcia 2 otvorí';
  -- nezmysly v odpovediach sa ignorujú
  z := skolenie_test_zacat(9701, false);
  assert z->>'pokus' <> z2->>'pokus', 'po odovzdaní nezačal nový pokus';
  v := skolenie_test_odovzdat((z->>'pokus')::bigint, '{"x":1}');
  assert (v->>'body')::int = 4, 'prázdne odpovede: Q1 1 bod, Q2 3 body';
  -- úspech 6/6
  z := skolenie_test_zacat(9701, false);
  v := skolenie_test_odovzdat((z->>'pokus')::bigint, '[[2,0,7,"x"],[]]');
  assert (v->>'body')::int = 6 and (v->>'uspech')::boolean and v->'chybne' = '[]'::jsonb, 'úspech: ' || v::text;
end $$;

-- 3) po úspechu: Lekcia 2 a Test 2 odomknuté, Lekcia 3 a záverečný nie; stav ukazuje pokusy a najlepšie body
do $$
declare s jsonb := skolenie_stav(current_setting('test.rub')::bigint); t1 jsonb;
begin
  assert (select string_agg((x->>'odomknuty'), ',' order by n) from jsonb_array_elements(s->'dokumenty') with ordinality a(x, n)) = 'true,true,true,false', 'po teste 1: ' || (s->'dokumenty')::text;
  select x into t1 from jsonb_array_elements(s->'testy') x where (x->>'id')::int = 9701;
  assert (t1->>'uspech')::boolean and (t1->>'pokusov')::int = 3 and (t1->>'najlepsie')::int = 6 and (t1->'posledny'->>'body')::int = 6, 'stav testu 1: ' || t1::text;
  assert _dokument_subor('1/skol-test-0003.pdf', false), 'lekcia 2 sa po úspechu neotvorí';
  assert dokument_citanie_start(9603, false) is not null, 'lekcia 2 sa nezapísala';
  assert not _dokument_subor('1/skol-test-0004.pdf', false), 'lekcia 3 sa otvorí pred testom 2';
end $$;

-- 4) čas: pokus po limite je neúspešný aj so všetkými bodmi
reset role;
update skolenie_testy set minuty = 1 where id = 9702;
set role authenticated;
do $$
declare z jsonb := skolenie_test_zacat(9702, false); v jsonb;
begin
  reset role;
  update skolenie_pokusy set zaciatok = now() - interval '5 minutes' where id = (z->>'pokus')::bigint;
  set role authenticated;
  v := skolenie_test_odovzdat((z->>'pokus')::bigint, '[[0,1,2]]');
  assert (v->>'body')::int = 3 and (v->>'po_case')::boolean and not (v->>'uspech')::boolean, 'po čase: ' || v::text;
  assert not _dokument_subor('1/skol-test-0004.pdf', false), 'lekcia 3 sa otvorila po teste po čase';
  z := skolenie_test_zacat(9702, false);
  v := skolenie_test_odovzdat((z->>'pokus')::bigint, '[[0,1,2]]');
  assert (v->>'uspech')::boolean, 'test 2 v čase';
  assert _dokument_subor('1/skol-test-0004.pdf', false), 'lekcia 3 sa po teste 2 neotvorí';
  assert (select (x->>'odomknuty')::boolean from jsonb_array_elements(skolenie_stav(current_setting('test.rub')::bigint)->'testy') x where (x->>'id')::int = 9704), 'záverečný sa neodomkol';
end $$;

-- 5) cudzí pokus sa odovzdať nedá; admin vidí všetko s kľúčom, maklér prehľad nie
reset role;
select set_config('test.pokus', (select max(id)::text from skolenie_pokusy), false);
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
do $$
declare s jsonb := skolenie_stav(current_setting('test.rub')::bigint);
begin
  assert (select string_agg((x->>'odomknuty'), ',' order by n) from jsonb_array_elements(s->'dokumenty') with ordinality a(x, n)) = 'true,true,false,false', 'Peter má postup Jany';
  begin perform skolenie_test_odovzdat(current_setting('test.pokus')::bigint, '[]'); assert false, 'Peter odovzdal Janin pokus';
  exception when raise_exception then null; end;
  begin perform skolenie_vysledky(current_setting('test.rub')::bigint); assert false, 'maklér vidí výsledky všetkých';
  exception when others then null; end;
end $$;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
do $$
declare v jsonb := skolenie_vysledky(current_setting('test.rub')::bigint); s jsonb := skolenie_stav(current_setting('test.rub')::bigint);
begin
  assert jsonb_array_length(v->'testy') = 4 and v::text like '%"ok": true%', 'admin nevidí testy s kľúčom';
  assert (select count(*) from jsonb_array_elements(v->'pokusy') x where x->>'makler_id' = '22222222-2222-2222-2222-222222222222') = 5, 'pokusy Jany: ' || jsonb_array_length(v->'pokusy');
  assert (select count(*) from jsonb_array_elements(v->'pokusy') x where (x->>'po_case')::boolean) = 1, 'pokus po čase';
  assert (select x->'odpovede' from jsonb_array_elements(v->'pokusy') x where (x->>'body')::int = 6) = '[[0,2],[]]'::jsonb, 'uložené odpovede bez nezmyslov';
  assert (select bool_and((x->>'odomknuty')::boolean) from jsonb_array_elements(s->'dokumenty') x), 'admin nemá všetko odomknuté';
  assert jsonb_array_length(s->'testy') = 4, 'admin nevidí nezaradený test';
  -- zaradenie testu: za lekciu 3, späť nikam, na koniec; z inej podrubriky nie
  perform skolenie_test_zaradit(9703, 9604, false);
  begin perform skolenie_test_zaradit(9703, 9605, false);
    assert false, 'test sa zaradil k lekcii z inej podrubriky';
  exception when raise_exception then null; end;
end $$;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
do $$
declare s jsonb := skolenie_stav(current_setting('test.rub')::bigint);
begin
  assert (select (x->>'odomknuty')::boolean from jsonb_array_elements(s->'testy') x where (x->>'id')::int = 9703), 'zaradený test za lekciou 3 nie je odomknutý';
  assert not (select (x->>'odomknuty')::boolean from jsonb_array_elements(s->'testy') x where (x->>'id')::int = 9704), 'záverečný je odomknutý pred posledným testom';
end $$;

-- 6) obyčajná podrubrika (nie postupná) sa nemení: všetko otvorené
do $$
declare s jsonb := skolenie_stav((select id from dokumenty_rubriky where nazov like 'Manuál Týpka%'));
begin
  assert not (s->>'postupne')::boolean and jsonb_array_length(s->'testy') = 0, 'manuál nie je obyčajná podrubrika';
end $$;

-- 7) zamknutá podrubrika: maklér stav nedostane, admin áno
reset role;
update dokumenty_rubriky set zamknuta = true where nazov = 'Školiaci program';
set role authenticated;
do $$ begin
  perform skolenie_stav(current_setting('test.rub')::bigint); assert false, 'maklér dostal stav zamknutej podrubriky';
exception when raise_exception then null;
end $$;
do $$ begin
  perform skolenie_test_zacat(9701, false); assert false, 'maklér začal test v zamknutej podrubrike';
exception when insufficient_privilege then null;
end $$;
reset role;

-- 8) úprava podrubriky bez „postupne“ ho nevypne; zmazanie lekcie urobí z testu nezaradený
do $$ begin
  assert (select postupne from dokumenty_rubriky where nazov = 'Školiaci program'), 'postupne sa stratilo';
end $$;
delete from dokumenty where id = 9602;
do $$ begin
  assert (select dokument_id is null and not na_konci from skolenie_testy where id = 9701), 'test zmazanej lekcie nie je nezaradený';
  assert (select count(*) from skolenie_pokusy where test_id = 9701) = 3, 'pokusy sa stratili';
end $$;
