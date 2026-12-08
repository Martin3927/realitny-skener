-- Databázový test: Dokumenty – čítajú všetci aktívni makléri kancelárie, podrubriky a PDF mení len administrátor,
-- súbory v úložisku vidí len vlastná kancelária a len zapísané dokumenty, iná kancelária nevidí nič (migrácia 173).
\set ON_ERROR_STOP on
insert into kancelarie (nazov) values ('Iná kancelária');
insert into auth.users (id, email) values ('bbbbbbbb-0000-0000-0000-0000000000b1', 'b@ina.sk');
insert into makleri (id, meno, email, rola, aktivny, kancelaria_id) values
  ('bbbbbbbb-0000-0000-0000-0000000000b1', 'Konkurent', 'b@ina.sk', 'admin', true, (select id from kancelarie where nazov = 'Iná kancelária'));
create function pg_temp.pokus_prejde(p_sql text) returns boolean language plpgsql as $$
begin
  execute p_sql;
  return true;
exception when others then
  return false;
end $$;

-- zamknutý Školiaci program (migrácia 192) má vlastný test – tu sa skúša len základ z migrácie 173
delete from dokumenty_rubriky where kancelaria_id = 1 and nazov = 'Školiaci program';

-- ---------------------------------------------------------------- Alpha má od začiatku dve podrubriky
do $$ begin
  assert (select count(*) from dokumenty_rubriky where kancelaria_id = 1) = 2, 'dve podrubriky pre Alpha';
  assert (select string_agg(nazov, ' | ' order by poradie) from dokumenty_rubriky) = 'Manuál Týpka – Realitný skener | Telefonáty pre maklérov', 'názvy a poradie';
end $$;

-- ---------------------------------------------------------------- maklér (Jana) číta, ale nič nemení
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
do $$ begin
  assert (select count(*) from dokumenty_rubriky) = 2, 'maklér vidí podrubriky';
  begin
    perform dokumenty_rubrika_ulozit('{"nazov":"Moja"}');
    assert false, 'maklér nezaloží podrubriku';
  exception when insufficient_privilege then null;
  end;
  assert not pg_temp.pokus_prejde($q$insert into dokumenty_rubriky (kancelaria_id, nazov) values (1, 'priamo')$q$), 'priamy zápis podrubriky';
  assert not pg_temp.pokus_prejde($q$select dokument_ulozit('{"rubrika_id":1,"nazov":"x","cesta":"1/abcdefgh-1234.pdf"}')$q$), 'maklér nepridá dokument';
  assert not _dokument_subor('1/abcdefgh-1234.pdf', true), 'maklér nenahrá súbor';
end $$;

-- ---------------------------------------------------------------- administrátor pridá podrubriku a dokument
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
select set_config('typek.r3', dokumenty_rubrika_ulozit('{"nazov":"  Zmluvy  ","popis":"Vzory","ikona":"zmluva"}')::text, false);
select set_config('typek.r1', (select id::text from dokumenty_rubriky where ikona = 'kniha'), false);
select set_config('typek.d1', (dokument_ulozit(jsonb_build_object('rubrika_id', current_setting('typek.r1'), 'nazov', 'Realitný skener – návod',
  'cesta', '1/aaaaaaaa-0000-0000-0000-000000000001.pdf', 'velkost', 123456, 'strany', 12))->>'id'), false);
select set_config('typek.d2', (dokument_ulozit(jsonb_build_object('rubrika_id', current_setting('typek.r1'), 'nazov', 'Prevzatie inzerátu',
  'cesta', '1/aaaaaaaa-0000-0000-0000-000000000002.pdf', 'strany', 3))->>'id'), false);
do $$ declare r dokumenty_rubriky; d dokumenty;
begin
  select * into r from dokumenty_rubriky where id = current_setting('typek.r3')::bigint;
  assert r.nazov = 'Zmluvy' and r.ikona = 'zmluva' and r.poradie = 3 and r.kancelaria_id = 1, 'nová podrubrika na konci: ' || r.poradie;
  select * into d from dokumenty where id = current_setting('typek.d1')::bigint;
  assert d.kancelaria_id = 1 and d.strany = 12 and d.velkost = 123456 and d.poradie = 1 and d.nahral = '11111111-1111-1111-1111-111111111111', 'dokument uložený';
  assert (select poradie from dokumenty where id = current_setting('typek.d2')::bigint) = 2, 'druhý dokument za prvým';
  assert dokumenty_rubrika_ulozit(jsonb_build_object('id', r.id, 'nazov', 'Zmluvy a vzory', 'ikona', 'nezmysel')) = r.id, 'úprava podrubriky';
  assert (select ikona from dokumenty_rubriky where id = r.id) = 'dokument', 'neznáma ikona = dokument';
  assert not pg_temp.pokus_prejde($q$select dokumenty_rubrika_ulozit('{"nazov":"   "}')$q$), 'prázdny názov';
  assert not pg_temp.pokus_prejde(format('select dokument_ulozit(%L)', jsonb_build_object('rubrika_id', r.id, 'nazov', 'Cudzia cesta', 'cesta', '2/aaaaaaaa-0000.pdf'))), 'cesta inej kancelárie';
  assert not pg_temp.pokus_prejde(format('select dokument_ulozit(%L)', jsonb_build_object('rubrika_id', r.id, 'nazov', 'Zlá cesta', 'cesta', '1/../x.pdf'))), 'zlá cesta';
  assert not pg_temp.pokus_prejde(format('select dokument_ulozit(%L)', jsonb_build_object('rubrika_id', r.id, 'nazov', 'Bez PDF'))), 'nový dokument bez PDF';
  assert not pg_temp.pokus_prejde(format('select dokument_ulozit(%L)', jsonb_build_object('rubrika_id', r.id, 'nazov', 'Duplicitný',
    'cesta', '1/aaaaaaaa-0000-0000-0000-000000000001.pdf'))), 'ten istý súbor dvakrát';
  assert _dokument_subor('1/aaaaaaaa-0000-0000-0000-000000000009.pdf', true), 'administrátor nahrá súbor';
  assert not _dokument_subor('2/aaaaaaaa-0000-0000-0000-000000000009.pdf', true), 'nie do cudzej kancelárie';
  assert not _dokument_subor('1/aaaaaaaa-0000-0000-0000-000000000009.exe', true), 'len PDF';
end $$;

-- ---------------------------------------------------------------- Jana číta zapísané súbory, iné nie
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
do $$ begin
  assert (select count(*) from dokumenty) = 2, 'maklér vidí dokumenty';
  assert _dokument_subor('1/aaaaaaaa-0000-0000-0000-000000000001.pdf', false), 'maklér otvorí zapísaný dokument';
  assert not _dokument_subor('1/aaaaaaaa-0000-0000-0000-000000000009.pdf', false), 'nezapísaný súbor neotvorí';
  assert not _dokument_subor('1/aaaaaaaa-0000-0000-0000-000000000001.pdf', true), 'súbor nezmaže ani neprepíše';
  assert not pg_temp.pokus_prejde(format('select dokument_zmazat(%s)', current_setting('typek.d1'))), 'maklér dokument nezmaže';
  assert not pg_temp.pokus_prejde(format('update dokumenty set nazov = %L where id = %s', 'x', current_setting('typek.d1')))
    or (select nazov from dokumenty where id = current_setting('typek.d1')::bigint) <> 'x', 'priama zmena v tabuľke';
end $$;

-- ---------------------------------------------------------------- iná kancelária nevidí nič
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-0000000000b1","role":"authenticated"}', false);
do $$ begin
  assert (select count(*) from dokumenty_rubriky) = 0 and (select count(*) from dokumenty) = 0, 'iná kancelária nevidí podrubriky ani dokumenty';
  assert not _dokument_subor('1/aaaaaaaa-0000-0000-0000-000000000001.pdf', false), 'ani súbor';
  assert not _dokument_subor('1/aaaaaaaa-0000-0000-0000-000000000001.pdf', true), 'ani ho nezmaže';
  assert not pg_temp.pokus_prejde(format('select dokument_zmazat(%s)', current_setting('typek.d1'))), 'cudzí dokument nezmaže';
  assert not pg_temp.pokus_prejde(format('select dokumenty_rubrika_zmazat(%s)', current_setting('typek.r1'))), 'cudziu podrubriku nezmaže';
  assert not pg_temp.pokus_prejde(format('select dokument_ulozit(%L)', jsonb_build_object('id', current_setting('typek.d1'), 'nazov', 'Ukradnuté'))), 'cudzí dokument neupraví';
  -- vlastná podrubrika ide do jeho kancelárie
  perform dokumenty_rubrika_ulozit('{"nazov":"Naše postupy"}');
  assert (select count(*) from dokumenty_rubriky) = 1 and (select poradie from dokumenty_rubriky) = 1, 'jeho prvá podrubrika';
end $$;

-- ---------------------------------------------------------------- administrátor: nahradenie, presun, poradie, mazanie
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
do $$ declare v jsonb; c text; cesty text[];
begin
  assert (select count(*) from dokumenty_rubriky) = 3, 'Alpha nevidí podrubriku inej kancelárie';
  -- nahradenie novou verziou PDF
  v := dokument_ulozit(jsonb_build_object('id', current_setting('typek.d1'), 'nazov', 'Realitný skener – návod 2', 'cesta', '1/aaaaaaaa-0000-0000-0000-000000000003.pdf', 'strany', 14, 'velkost', 999));
  assert v->>'stara_cesta' = '1/aaaaaaaa-0000-0000-0000-000000000001.pdf', 'vráti starú cestu na zmazanie: ' || v::text;
  assert (select strany from dokumenty where id = current_setting('typek.d1')::bigint) = 14, 'nové strany';
  -- len premenovanie nemení súbor ani strany
  v := dokument_ulozit(jsonb_build_object('id', current_setting('typek.d1'), 'nazov', 'Realitný skener', 'popis', 'Aktuálna verzia'));
  assert v->>'stara_cesta' is null and (select strany from dokumenty where id = current_setting('typek.d1')::bigint) = 14, 'premenovanie';
  -- poradie dokumentov a podrubrík
  perform dokumenty_poradie(current_setting('typek.r1')::bigint, array[current_setting('typek.d2')::bigint, current_setting('typek.d1')::bigint]);
  assert (select poradie from dokumenty where id = current_setting('typek.d2')::bigint) = 1, 'poradie dokumentov';
  perform dokumenty_poradie(null, array[current_setting('typek.r3')::bigint]);
  assert (select poradie from dokumenty_rubriky where id = current_setting('typek.r3')::bigint) = 1, 'poradie podrubrík';
  -- presun do inej podrubriky
  perform dokument_ulozit(jsonb_build_object('id', current_setting('typek.d2'), 'nazov', 'Prevzatie inzerátu', 'rubrika_id', current_setting('typek.r3')));
  assert (select rubrika_id from dokumenty where id = current_setting('typek.d2')::bigint) = current_setting('typek.r3')::bigint, 'presunutý';
  -- zmazanie dokumentu a podrubriky
  c := dokument_zmazat(current_setting('typek.d2')::bigint);
  assert c = '1/aaaaaaaa-0000-0000-0000-000000000002.pdf', 'cesta zmazaného';
  cesty := dokumenty_rubrika_zmazat(current_setting('typek.r1')::bigint);
  assert cesty = array['1/aaaaaaaa-0000-0000-0000-000000000003.pdf'], 'cesty súborov podrubriky: ' || cesty::text;
  assert (select count(*) from dokumenty) = 0 and (select count(*) from dokumenty_rubriky) = 2, 'zmazané';
end $$;

-- ---------------------------------------------------------------- neaktívny maklér nevidí nič
reset role;
select set_config('request.jwt.claims', '', false);
update makleri set aktivny = false where id = '33333333-3333-3333-3333-333333333333';
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
do $$ begin
  assert (select count(*) from dokumenty_rubriky) = 0, 'neaktívny maklér nevidí podrubriky';
end $$;
reset role;
select 'dokumenty: OK';
