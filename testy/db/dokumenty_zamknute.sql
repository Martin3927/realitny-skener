-- Zamknutá podrubrika Dokumentov (migrácia 192). Spúšťa testy/spusti_testy.sh.
-- Maklér vidí len dlaždicu (podrubriku), nie dokumenty v nej ani ich súbor, a nezapíše si čítanie; admin vidí všetko a zámok prepína.
\set ON_ERROR_STOP on

-- Alpha má zamknutý Školiaci program na konci
do $$ begin
  assert (select zamknuta from dokumenty_rubriky where kancelaria_id = 1 and nazov = 'Školiaci program'), 'Školiaci program nie je zamknutý';
  assert (select ikona from dokumenty_rubriky where kancelaria_id = 1 and nazov = 'Školiaci program') = 'skola', 'ikona Školiaceho programu';
  assert (select nazov from dokumenty_rubriky where kancelaria_id = 1 order by poradie desc limit 1) = 'Školiaci program', 'Školiaci program nie je posledný';
  assert (select count(*) from dokumenty_rubriky where zamknuta) = 1, 'zamknutá je len jedna podrubrika';
end $$;

-- migrácia je opakovateľná a druhý Školiaci program nepridá
\o /dev/null
\ir ../../supabase/migrations/192_dokumenty_zamknute.sql
\o
do $$ begin
  assert (select count(*) from dokumenty_rubriky where nazov = 'Školiaci program') = 1, 'Školiaci program pribudol dvakrát';
end $$;

insert into dokumenty (id, kancelaria_id, rubrika_id, nazov, cesta, velkost, strany, poradie) overriding system value
  select 9501, 1, id, 'Lekcia 1', '1/test-zamok-0001.pdf', 1000, 7, 1 from dokumenty_rubriky where nazov = 'Školiaci program';
insert into dokumenty (id, kancelaria_id, rubrika_id, nazov, cesta, velkost, strany, poradie) overriding system value
  select 9502, 1, id, 'Návod', '1/test-zamok-0002.pdf', 1000, 3, 1 from dokumenty_rubriky where nazov like 'Manuál Týpka%';

-- 1) maklér: podrubriku vidí (dlaždica so zámkom), dokument v nej nie, súbor neotvorí, čítanie nezapíše
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
do $$
declare v_id bigint;
begin
  assert (select count(*) from dokumenty_rubriky where nazov = 'Školiaci program' and zamknuta) = 1, 'maklér nevidí zamknutú dlaždicu';
  assert (select count(*) from dokumenty where id = 9501) = 0, 'maklér vidí dokument zo zamknutej podrubriky';
  assert (select count(*) from dokumenty where id = 9502) = 1, 'maklér nevidí bežný dokument';
  assert not _dokument_subor('1/test-zamok-0001.pdf', false), 'maklér otvorí súbor zo zamknutej podrubriky';
  assert _dokument_subor('1/test-zamok-0002.pdf', false), 'maklér neotvorí bežný súbor';
  begin
    perform dokument_citanie_start(9501, false);
    assert false, 'maklér si zapísal čítanie zamknutého dokumentu';
  exception when insufficient_privilege then null;
  end;
  v_id := dokument_citanie_start(9502, false);
  assert v_id is not null, 'bežné čítanie sa nezapísalo';
  begin
    perform dokumenty_rubrika_zamknut((select id from dokumenty_rubriky where nazov = 'Školiaci program'), false);
    assert false, 'maklér odomkol podrubriku';
  exception when others then null;
  end;
end $$;

-- 2) admin: vidí dokument aj súbor, zapíše si čítanie; úprava bez „zamknuta“ zámok nezmení
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
do $$
declare r bigint := (select id from dokumenty_rubriky where nazov = 'Školiaci program'); v bigint;
begin
  assert (select count(*) from dokumenty where id = 9501) = 1, 'admin nevidí dokument v zamknutej podrubrike';
  assert _dokument_subor('1/test-zamok-0001.pdf', false), 'admin neotvorí súbor zo zamknutej podrubriky';
  assert dokument_citanie_start(9501, false) is not null, 'admin si nezapísal čítanie';
  perform dokumenty_rubrika_ulozit(jsonb_build_object('id', r, 'nazov', 'Školiaci program', 'popis', 'nový popis', 'ikona', 'skola'));
  assert (select zamknuta from dokumenty_rubriky where id = r), 'úprava bez zámku podrubriku odomkla';
  -- nová podrubrika so zámkom aj bez
  v := dokumenty_rubrika_ulozit('{"nazov":"Tajné","zamknuta":true}');
  assert (select zamknuta from dokumenty_rubriky where id = v), 'nová zamknutá podrubrika nie je zamknutá';
  v := dokumenty_rubrika_ulozit('{"nazov":"Verejné"}');
  assert not (select zamknuta from dokumenty_rubriky where id = v), 'nová podrubrika je predvolene zamknutá';
  -- odomknutie
  assert dokumenty_rubrika_zamknut(r, false) = false, 'odomknutie vrátilo zlú hodnotu';
end $$;

-- 3) po odomknutí maklér vidí dokument aj súbor a môže čítať
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
do $$ begin
  assert (select count(*) from dokumenty where id = 9501) = 1, 'po odomknutí maklér nevidí dokument';
  assert _dokument_subor('1/test-zamok-0001.pdf', false), 'po odomknutí maklér neotvorí súbor';
  assert dokument_citanie_start(9501, false) is not null, 'po odomknutí sa čítanie nezapísalo';
end $$;

-- 4) znova zamknúť cez úpravu podrubriky → maklér stratí prístup
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
select dokumenty_rubrika_ulozit(jsonb_build_object('id', (select id from dokumenty_rubriky where nazov = 'Školiaci program'), 'nazov', 'Školiaci program', 'ikona', 'skola', 'zamknuta', true));
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
do $$ begin
  assert (select count(*) from dokumenty where id = 9501) = 0, 'po zamknutí maklér stále vidí dokument';
  assert not _dokument_subor('1/test-zamok-0001.pdf', false), 'po zamknutí maklér stále otvorí súbor';
end $$;

-- 5) iná kancelária nezamkne cudziu podrubriku
reset role;
select set_config('request.jwt.claims', '', false);
insert into kancelarie (nazov) values ('Iná kancelária Z');
insert into auth.users (id, email) values ('bbbbbbbb-0000-0000-0000-0000000000c1', 'c@ina.sk');
insert into makleri (id, meno, email, rola, aktivny, kancelaria_id) values
  ('bbbbbbbb-0000-0000-0000-0000000000c1', 'Konkurent Z', 'c@ina.sk', 'admin', true, (select id from kancelarie where nazov = 'Iná kancelária Z'));
select set_config('test.rub', (select id::text from dokumenty_rubriky where nazov like 'Manuál Týpka%'), false);
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-0000000000c1","role":"authenticated"}', false);
do $$ begin
  perform dokumenty_rubrika_zamknut(current_setting('test.rub')::bigint, true);
  assert false, 'iná kancelária zamkla podrubriku Alpha';
exception when raise_exception then null;
end $$;
reset role;
do $$ begin
  assert not (select zamknuta from dokumenty_rubriky where nazov like 'Manuál Týpka%'), 'podrubrika Alpha sa zamkla';
end $$;
