-- Povinné školenie a dokumenty zavreté počas testu (migrácia 195). Otázky sú vymyslené.
\set ON_ERROR_STOP on
-- zamknutá postupná podrubrika „AML“ s manuálom (3 strany) a testom za ním; iný dokument v otvorenej podrubrike
insert into dokumenty_rubriky (id, kancelaria_id, nazov, ikona, poradie, zamknuta, postupne) overriding system value values
  (9800, 1, 'AML', 'paragraf', 50, true, true);
insert into dokumenty (id, kancelaria_id, rubrika_id, nazov, cesta, velkost, strany, poradie) overriding system value values
  (9801, 1, 9800, 'AML manuál', '1/pov-test-0001.pdf', 1000, 3, 1),
  (9802, 1, (select id from dokumenty_rubriky where nazov like 'Manuál Týpka%'), 'Návod', '1/pov-test-0002.pdf', 1000, 2, 1);
insert into skolenie_testy (id, kancelaria_id, rubrika_id, dokument_id, nazov, otazky, min_body, minuty) overriding system value values
  (9811, 1, 9800, 9801, 'AML test',
   '[{"t":"Q1","m":[{"t":"a","ok":true},{"t":"b","ok":false},{"t":"c","ok":false}]},{"t":"Q2","m":[{"t":"a","ok":true},{"t":"b","ok":true},{"t":"c","ok":false}]}]', 6, 15),
  (9812, 1, 9800, null, 'Nezaradený', '[{"t":"X","m":[{"t":"a","ok":true}]}]', 1, 15);
-- Peter nemá právo Dokumenty
update makleri set pristup = array_remove(coalesce(pristup, '{}'), 'dokumenty') where id = '33333333-3333-3333-3333-333333333333';

set role authenticated;
-- 1) maklér nič nepriradí, tabuľka nie je prístupná, bez priradenia nič povinné
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
do $$ begin
  begin perform 1 from skolenie_povinne; assert false, 'maklér číta tabuľku povinných';
  exception when insufficient_privilege then null; end;
  begin perform skolenie_povinne_priradit(9811, '22222222-2222-2222-2222-222222222222'); assert false, 'maklér si priradil školenie';
  exception when others then null; end;
  begin perform skolenie_povinne_makler('22222222-2222-2222-2222-222222222222'); assert false, 'maklér vidí prehľad pri maklérovi';
  exception when others then null; end;
  assert skolenie_povinne_moje() = '[]'::jsonb, 'bez priradenia je niečo povinné';
  assert not _dokument_subor('1/pov-test-0001.pdf', false), 'zamknutý manuál sa otvorí bez priradenia';
  assert _dokument_subor('1/pov-test-0002.pdf', false), 'obyčajný dokument sa neotvorí';
  assert dokumenty_test_bezi() is null, 'test beží bez testu';
end $$;

-- 2) admin priradí Jane a Petrovi (Peter bez práva Dokumenty); nezaradený test sa priradiť nedá
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
do $$ begin
  perform skolenie_povinne_priradit(9811, '22222222-2222-2222-2222-222222222222');
  perform skolenie_povinne_priradit(9811, '33333333-3333-3333-3333-333333333333');
  begin perform skolenie_povinne_priradit(9812, '22222222-2222-2222-2222-222222222222'); assert false, 'priradil sa nezaradený test';
  exception when invalid_parameter_value then null; end;
  assert jsonb_array_length(skolenie_povinne_prehlad(9811)) = 2, 'prehľad priradených';
end $$;

-- 3) Jana: školenie je povinné, manuál sa otvorí aj zo zamknutej podrubriky; test pred „Prečítal som si“ nie
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
do $$
declare m jsonb := skolenie_povinne_moje(); c bigint;
begin
  assert jsonb_array_length(m) = 1 and (m->0->>'test_id')::int = 9811 and m->0->>'precital' is null, 'povinné: ' || m::text;
  assert (m->0->'dokument'->>'id')::int = 9801 and (m->0->>'max_body')::int = 6 and m->0->>'precitane_po' is null, 'údaje lekcie: ' || m::text;
  assert m::text not like '%"ok"%', 'povinné prezradilo kľúč';
  assert _dokument_subor('1/pov-test-0001.pdf', false), 'povinný manuál sa neotvorí';
  begin perform skolenie_test_zacat(9811, false); assert false, 'test sa začal bez prečítania';
  exception when insufficient_privilege then null; end;
  begin perform skolenie_povinne_precital(9811); assert false, 'prečítané bez čítania';
  exception when insufficient_privilege then null; end;
  -- číta len po 2. stranu → nestačí; po 3. stranu → stačí
  c := dokument_citanie_start(9801, false);
  perform dokument_citanie_ping(c, 30, 2);
  begin perform skolenie_povinne_precital(9811); assert false, 'prečítané len po 2. stranu';
  exception when insufficient_privilege then null; end;
  perform dokument_citanie_ping(c, 60, 3);
  perform skolenie_povinne_precital(9811);
  assert skolenie_povinne_moje()->0->>'precital' is not null, 'prečítanie sa nezapísalo';
end $$;

-- 4) počas testu: žiadne PDF ani zápis otvorenia (ani obyčajného dokumentu), test beží; neúspech → späť k manuálu
do $$
declare z jsonb := skolenie_test_zacat(9811, false); v jsonb;
begin
  assert (z->>'povinny')::boolean and z::text not like '%"ok"%', 'začatie povinného: ' || z::text;
  assert dokumenty_test_bezi() = 'AML test', 'rozpracovaný test sa nehlási';
  assert not _dokument_subor('1/pov-test-0001.pdf', false), 'manuál sa otvorí počas testu';
  assert not _dokument_subor('1/pov-test-0002.pdf', false), 'iný dokument sa otvorí počas testu';
  begin perform dokument_citanie_start(9802, false); assert false, 'otvorenie počas testu sa zapísalo';
  exception when sqlstate 'TYTST' then null; end;
  assert (skolenie_povinne_moje()->0->>'rozpracovany') is not null, 'povinné nehlási rozpracovaný test';
  -- 4 z 6 → neúspech (treba 6)
  v := skolenie_test_odovzdat((z->>'pokus')::bigint, '[[0],[0]]');
  assert not (v->>'uspech')::boolean and (v->>'povinny')::boolean, 'neúspech: ' || v::text;
  assert dokumenty_test_bezi() is null, 'po odovzdaní test stále beží';
  assert _dokument_subor('1/pov-test-0002.pdf', false), 'po teste sa dokument neotvorí';
  assert skolenie_povinne_moje()->0->>'precital' is null, 'po neúspechu ostalo prečítané';
  assert skolenie_povinne_moje()->0->>'precitane_po' is null, 'staré čítanie sa počíta aj po neúspechu';
  begin perform skolenie_test_zacat(9811, false); assert false, 'po neúspechu test znova bez čítania';
  exception when insufficient_privilege then null; end;
end $$;

-- 5) znova prečíta, zloží 6/6 → splnené, nič povinné; zamknutý manuál sa jej už neotvorí
do $$
declare c bigint := dokument_citanie_start(9801, true); z jsonb; v jsonb;
begin
  perform dokument_citanie_ping(c, 40, 99);   -- strana sa oreže na počet strán
  perform skolenie_povinne_precital(9811);
  z := skolenie_test_zacat(9811, false);
  v := skolenie_test_odovzdat((z->>'pokus')::bigint, '[[0],[0,1]]');
  assert (v->>'uspech')::boolean and (v->>'body')::int = 6, 'úspech: ' || v::text;
  assert skolenie_povinne_moje() = '[]'::jsonb, 'po úspechu je stále povinné';
  assert not _dokument_subor('1/pov-test-0001.pdf', false), 'po splnení sa zamknutý manuál otvorí';
end $$;

-- 6) Peter bez práva Dokumenty: povinný manuál áno, iné dokumenty nie
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
do $$ begin
  assert jsonb_array_length(skolenie_povinne_moje()) = 1, 'Peter nemá povinné';
  assert _dokument_subor('1/pov-test-0001.pdf', false), 'Peter neotvorí povinný manuál';
  assert not _dokument_subor('1/pov-test-0002.pdf', false), 'Peter otvorí dokument bez práva';
  assert dokument_citanie_start(9801, false) is not null, 'Petrovi sa nezapísalo čítanie povinného';
  begin perform dokument_citanie_start(9802, false); assert false, 'Petrovi sa zapísal dokument bez práva';
  exception when insufficient_privilege then null; end;
end $$;

-- 7) admin: prehľad, zopakovanie splneného, zrušenie; admin počas vlastného testu tiež nečíta, nahrávať môže
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
do $$
declare p jsonb := skolenie_povinne_prehlad(9811); j jsonb; z jsonb;
begin
  select x into j from jsonb_array_elements(p) x where x->>'makler_id' = '22222222-2222-2222-2222-222222222222';
  assert j->>'splnene' is not null and (j->>'pokusov')::int = 2 and (j->>'najlepsie')::int = 6, 'prehľad Jany: ' || j::text;
  perform skolenie_povinne_priradit(9811, '22222222-2222-2222-2222-222222222222');   -- znova
  select x into j from jsonb_array_elements(skolenie_povinne_prehlad(9811)) x where x->>'makler_id' = '22222222-2222-2222-2222-222222222222';
  assert j->>'splnene' is null and j->>'precital' is null and (j->>'pokusov')::int = 0, 'zopakovanie: ' || j::text;
  -- prehľad pri maklérovi (migrácia 196): len testy zaradené za lekciou, Peter priradený a nezačal
  j := skolenie_povinne_makler('33333333-3333-3333-3333-333333333333');
  assert jsonb_array_length(j) = 1 and (j->0->>'test_id')::int = 9811 and j->0->>'priradene' is not null and j->0->>'splnene' is null, 'pri Petrovi: ' || j::text;
  assert j::text not like '%"ok"%', 'prehľad pri maklérovi prezradil kľúč';
  perform skolenie_povinne_zrusit(9811, '33333333-3333-3333-3333-333333333333');
  assert jsonb_array_length(skolenie_povinne_prehlad(9811)) = 1, 'zrušenie';
  assert skolenie_povinne_makler('33333333-3333-3333-3333-333333333333')->0->>'priradene' is null, 'po zrušení pri Petrovi stále priradené';
  -- admin bez priradenia test začne (podrubrika zamknutá, admin smie); počas neho nečíta, zapisovať smie
  z := skolenie_test_zacat(9811, false);
  assert not _dokument_subor('1/pov-test-0002.pdf', false), 'admin číta počas testu';
  assert _dokument_subor('1/pov-test-0003.pdf', true), 'admin nemôže nahrávať počas testu';
  perform skolenie_test_odovzdat((z->>'pokus')::bigint, '[]');
  assert _dokument_subor('1/pov-test-0002.pdf', false), 'admin po teste nečíta';
end $$;

-- 8) test, ktorý vypršal bez odovzdania, dokumenty už nezatvára
reset role;
update skolenie_pokusy set zaciatok = now() - interval '20 minutes', odovzdane = null where id = (select max(id) from skolenie_pokusy);
set role authenticated;
do $$ begin
  assert dokumenty_test_bezi() is null, 'vypršaný test stále beží';
  assert _dokument_subor('1/pov-test-0002.pdf', false), 'vypršaný test zatvára dokumenty';
end $$;
reset role;
