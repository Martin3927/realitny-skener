-- Kto a ako dlho čítal dokumenty (migrácia 176). Spúšťa testy/spusti_testy.sh.
\set ON_ERROR_STOP on

insert into dokumenty_rubriky (id, kancelaria_id, nazov, popis, ikona, poradie) overriding system value values (9301, 1, 'Manuál', '', 'kniha', 1);
insert into dokumenty (id, kancelaria_id, rubrika_id, nazov, cesta, velkost, strany, poradie) overriding system value
  values (9401, 1, 9301, 'Návod', '1/test-citanie-0001.pdf', 1000, 3, 1);
-- konkurenčná kancelária s vlastným dokumentom
insert into kancelarie (nazov) values ('Iná kancelária');
insert into auth.users (id, email) values ('bbbbbbbb-0000-0000-0000-0000000000b1', 'b@ina.sk');
insert into makleri (id, meno, email, rola, aktivny, kancelaria_id)
  values ('bbbbbbbb-0000-0000-0000-0000000000b1', 'Konkurent', 'b@ina.sk', 'admin', true, (select id from kancelarie where nazov = 'Iná kancelária'));
insert into dokumenty_rubriky (id, kancelaria_id, nazov, popis, ikona, poradie) overriding system value
  values (9302, (select id from kancelarie where nazov = 'Iná kancelária'), 'Ich manuál', '', 'kniha', 1);
insert into dokumenty (id, kancelaria_id, rubrika_id, nazov, cesta, velkost, strany, poradie) overriding system value
  values (9402, (select id from kancelarie where nazov = 'Iná kancelária'), 9302, 'Ich návod', '9/test-citanie-0002.pdf', 1000, 2, 1);

create temp table _id (n text primary key, v bigint);
grant all on _id to authenticated;

-- 1) Jana otvorí dokument → záznam
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
insert into _id select 'jana', dokument_citanie_start(9401, true);
do $$ begin
  begin perform dokument_citanie_start(9402, false); assert false, 'otvorila dokument inej kancelárie';
  exception when raise_exception then null; end;
  begin perform 1 from dokumenty_citanie; assert false, 'maklér číta tabuľku čítaní priamo';
  exception when insufficient_privilege then null; end;
  begin perform dokumenty_citanost(); assert false, 'maklér vidí prehľad čítania';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

-- 2) čas: nikdy viac, než reálne uplynulo (+5 s), nikdy nižšie; strana najviac počet strán
select dokument_citanie_ping((select v from _id where n = 'jana'), 3000, 2) from (select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false)) x;
do $$ begin
  assert (select sekundy <= 6 and max_strana = 2 and mobil from dokumenty_citanie where id = (select v from _id where n = 'jana')), 'čas prekročil reálne uplynutý čas';
end $$;
update dokumenty_citanie set zaciatok = now() - interval '10 minutes' where id = (select v from _id where n = 'jana');
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
select dokument_citanie_ping((select v from _id where n = 'jana'), 240, 99);
select dokument_citanie_ping((select v from _id where n = 'jana'), 100, 1);
reset role;
do $$ begin
  assert (select sekundy = 240 and max_strana = 3 from dokumenty_citanie where id = (select v from _id where n = 'jana')), 'čas alebo strana sa uložili zle (má byť 240 s, strana 3)';
end $$;

-- 3) Peter nezmení Janin záznam; maklér bez práva Dokumenty nezačne čítať
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
select dokument_citanie_ping((select v from _id where n = 'jana'), 590, 3);
reset role;
do $$ begin
  assert (select sekundy = 240 from dokumenty_citanie where id = (select v from _id where n = 'jana')), 'Peter zmenil Janin záznam';
end $$;
update makleri set pristup = array_remove(pristup, 'dokumenty') where id = '33333333-3333-3333-3333-333333333333';
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
do $$ begin
  perform dokument_citanie_start(9401, false); assert false, 'maklér bez práva Dokumenty začal čítať';
exception when insufficient_privilege then null;
end $$;
reset role;
update makleri set pristup = array_append(pristup, 'dokumenty') where id = '33333333-3333-3333-3333-333333333333';

-- 4) druhé otvorenie Jany + Peter; prehľad admina sčíta po maklérovi a nevidí cudziu kanceláriu
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
insert into _id select 'jana2', dokument_citanie_start(9401, false);
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
insert into _id select 'peter', dokument_citanie_start(9401, false);
reset role;
update dokumenty_citanie set sekundy = 60 where id = (select v from _id where n = 'jana2');
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-0000000000b1","role":"authenticated"}', false);
select dokument_citanie_start(9402, false);
do $$ begin
  assert (select count(*) from jsonb_array_elements(dokumenty_citanost()) e where (e->>'dokument_id')::bigint = 9401) = 0, 'konkurent vidí čítanie Alpha';
end $$;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
do $$ declare v jsonb := dokumenty_citanost(); j jsonb;
begin
  assert (select count(*) from jsonb_array_elements(v) e where (e->>'dokument_id')::bigint = 9402) = 0, 'Alpha vidí čítanie konkurenta';
  select e into j from jsonb_array_elements(v) e where e->>'makler_id' = '22222222-2222-2222-2222-222222222222';
  assert (j->>'otvorenia')::int = 2 and (j->>'sekundy')::int = 300 and (j->>'max_strana')::int = 3 and (j->>'mobil')::boolean,
    'prehľad Jany je zlý: ' || j::text;
  assert exists (select 1 from jsonb_array_elements(v) e where e->>'makler_id' = '33333333-3333-3333-3333-333333333333' and (e->>'otvorenia')::int = 1),
    'v prehľade chýba Peter';
end $$;
reset role;

-- 5) zmazanie dokumentu zmaže aj jeho záznamy
delete from dokumenty where id = 9401;
do $$ begin
  assert not exists (select 1 from dokumenty_citanie where dokument_id = 9401), 'záznamy čítania ostali po zmazaní dokumentu';
end $$;

select 'Kto a ako dlho čítal dokumenty – v poriadku';
