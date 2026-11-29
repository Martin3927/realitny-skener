-- Databázový test: Prebiehajúce obchody – maklér vidí svoje, administrátor všetky, sprístupnenie kolegovi len administrátorom
-- (kolega len číta), obchod k cudzej ponuke maklér nezaloží, iná kancelária nevidí nič.
\set ON_ERROR_STOP on
insert into kancelarie (nazov) values ('Iná kancelária');
insert into auth.users (id, email) values ('bbbbbbbb-0000-0000-0000-0000000000b1', 'b@ina.sk');
insert into makleri (id, meno, email, rola, aktivny, kancelaria_id) values
  ('bbbbbbbb-0000-0000-0000-0000000000b1', 'Konkurent', 'b@ina.sk', 'admin', true, (select id from kancelarie where nazov = 'Iná kancelária'));
insert into nehnutelnosti (makler_id, nazov, stav, transakcia, kategoria, typ, cena, obec, okres, historia_cien) values
  ('22222222-2222-2222-2222-222222222222', 'Byt Janin', 'aktivne', 'predaj', 'byty', '3-izbový byt', 120000, 'Levoča', 'Levoča', '[]'),
  ('33333333-3333-3333-3333-333333333333', 'Dom Petrov', 'aktivne', 'predaj', 'domy', 'Rodinný dom', 200000, 'Levoča', 'Levoča', '[]');
select set_config('typek.byt', (select id::text from nehnutelnosti where nazov = 'Byt Janin'), false);
select set_config('typek.dom', (select id::text from nehnutelnosti where nazov = 'Dom Petrov'), false);

-- bez zapnutých Prebiehajúcich obchodov (predvolene vypnuté) maklér nič nevidí ani nezaloží
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
do $$ begin
  assert not smie_obchody(), 'predvolene vypnuté';
  begin
    perform ulozit_obchod('{"nazov":"Bez práva"}');
    assert false, 'bez práva sa obchod nezaloží';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
select set_config('request.jwt.claims', '', false);
update makleri set pristup = array_append(pristup, 'obchody') where id in ('22222222-2222-2222-2222-222222222222', '33333333-3333-3333-3333-333333333333');
create function pg_temp.pokus_prejde(p_sql text) returns boolean language plpgsql as $$
begin
  execute p_sql;
  return true;
exception when others then
  return false;
end $$;

-- ---------------------------------------------------------------- Jana založí obchod k svojej ponuke
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
select set_config('typek.o1', ulozit_obchod(jsonb_build_object('nehnutelnost_id', current_setting('typek.byt'), 'predavajuci_meno', 'Ján Predávajúci',
  'kupujuci_meno', 'Eva Kupujúca', 'kupujuci_telefon', '0900 111 222', 'cena', '118000', 'provizia', '3', 'provizia_typ', 'pct',
  'sprostredkovanie', true, 'sprostredkovanie_typ', 'exkluzívna', 'stav', 'rezervacia', 'rezervacna', true, 'rezervacny_poplatok', '3000',
  'financovanie', 'hypoteka', 'financovanie_banka', 'Banka', 'financovanie_poznamka', 'Čaká sa na znalecký posudok',
  -- maklér si sprístupnenie ani iného makléra nenastaví
  'zdielane', jsonb_build_array('33333333-3333-3333-3333-333333333333'), 'makler_id', '33333333-3333-3333-3333-333333333333'))::text, false);
do $$ declare o obchody;
begin
  select * into o from obchody where id = current_setting('typek.o1')::bigint;
  assert o.nazov = 'Byt Janin' and o.makler_id = '22222222-2222-2222-2222-222222222222', 'názov z ponuky, maklér = zakladateľ';
  assert o.kancelaria_id = 1 and o.stav = 'rezervacia' and o.provizia = 3 and o.provizia_typ = 'pct' and o.cena = 118000, 'údaje uložené';
  assert o.zdielane = '{}', 'maklér nemôže sprístupniť kolegovi: ' || o.zdielane::text;
  assert o.financovanie = 'hypoteka' and o.financovanie_poznamka like 'Čaká%' and o.rezervacna and o.sprostredkovanie, 'financovanie a dohody';
  assert not pg_temp.pokus_prejde(format('select ulozit_obchod(%L)', jsonb_build_object('nehnutelnost_id', current_setting('typek.byt')))), 'druhý prebiehajúci obchod k tej istej ponuke';
  assert not pg_temp.pokus_prejde(format('select ulozit_obchod(%L)', jsonb_build_object('nehnutelnost_id', current_setting('typek.dom')))), 'obchod k cudzej ponuke';
  assert not pg_temp.pokus_prejde(format('select ulozit_obchod(%L)', jsonb_build_object('id', o.id, 'stav', 'nezmysel'))), 'neznámy stav';
  assert not pg_temp.pokus_prejde($q$insert into obchody (kancelaria_id, nazov) values (1, 'priamo')$q$), 'priamy zápis do tabuľky';
  assert not pg_temp.pokus_prejde(format('update obchody set stav = %L where id = %s', 'dokonceny', o.id)) or (select stav from obchody where id = o.id) = 'rezervacia', 'priama zmena v tabuľke';
end $$;
-- obchod bez ponuky
select set_config('typek.o2', ulozit_obchod('{"nazov":"Pozemok mimo ponuky","kupujuci_meno":"Adam"}')::text, false);
do $$ begin assert (select count(*) from obchody) = 2, 'Jana vidí svoje dva obchody'; end $$;

-- ---------------------------------------------------------------- Peter nevidí nič a nič nezmení
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
do $$ begin
  assert (select count(*) from obchody) = 0, 'Peter nevidí cudzie obchody';
  assert not pg_temp.pokus_prejde(format('select ulozit_obchod(%L)', jsonb_build_object('id', current_setting('typek.o1'), 'stav', 'zruseny'))), 'Peter neupraví cudzí obchod';
  assert not pg_temp.pokus_prejde(format('select zmazat_obchod(%s)', current_setting('typek.o1'))), 'Peter nezmaže cudzí obchod';
end $$;

-- ---------------------------------------------------------------- administrátor vidí všetky, sprístupní Petrovi
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
do $$ begin assert (select count(*) from obchody) = 2, 'administrátor vidí všetky'; end $$;
select ulozit_obchod(jsonb_build_object('id', current_setting('typek.o1'), 'stav', 'financovanie',
  'zdielane', jsonb_build_array('33333333-3333-3333-3333-333333333333', '22222222-2222-2222-2222-222222222222', 'bbbbbbbb-0000-0000-0000-0000000000b1')));
do $$ declare o obchody;
begin
  select * into o from obchody where id = current_setting('typek.o1')::bigint;
  assert o.zdielane = array['33333333-3333-3333-3333-333333333333']::uuid[], 'sprístupnené len kolegovi z kancelárie (nie maklérovi obchodu, nie cudziemu): ' || o.zdielane::text;
  assert o.stav = 'financovanie' and o.kupujuci_meno = 'Eva Kupujúca' and o.makler_id = '22222222-2222-2222-2222-222222222222', 'čiastočná úprava nezmaže ostatné údaje';
end $$;

-- Peter teraz obchod vidí, ale nezmení ho
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
do $$ begin
  assert (select count(*) from obchody) = 1 and (select kupujuci_meno from obchody) = 'Eva Kupujúca', 'Peter vidí sprístupnený obchod';
  assert not pg_temp.pokus_prejde(format('select ulozit_obchod(%L)', jsonb_build_object('id', current_setting('typek.o1'), 'stav', 'zruseny'))), 'sprístupnený obchod len číta';
end $$;

-- ---------------------------------------------------------------- Jana upraví stav, sprístupnenie ostane; dokončenie zapíše čas
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
select ulozit_obchod(jsonb_build_object('id', current_setting('typek.o1'), 'stav', 'dokonceny', 'zdielane', '[]'::jsonb));
do $$ declare o obchody;
begin
  select * into o from obchody where id = current_setting('typek.o1')::bigint;
  assert o.stav = 'dokonceny' and o.uzavrete is not null, 'dokončený s časom';
  assert cardinality(o.zdielane) = 1, 'maklér sprístupnenie nezruší';
  -- po dokončení sa k ponuke dá založiť nový obchod
  assert pg_temp.pokus_prejde(format('select ulozit_obchod(%L)', jsonb_build_object('nehnutelnost_id', current_setting('typek.byt')))), 'nový obchod po dokončení starého';
end $$;
select zmazat_obchod(current_setting('typek.o2')::bigint);
do $$ begin assert not exists (select 1 from obchody where id = current_setting('typek.o2')::bigint), 'maklér zmaže svoj obchod'; end $$;

-- ---------------------------------------------------------------- iná kancelária nevidí nič
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-0000000000b1","role":"authenticated"}', false);
do $$ begin
  assert (select count(*) from obchody) = 0, 'iná kancelária nevidí obchody';
  assert not pg_temp.pokus_prejde(format('select ulozit_obchod(%L)', jsonb_build_object('id', current_setting('typek.o1'), 'stav', 'zruseny'))), 'iná kancelária neupraví';
  assert not pg_temp.pokus_prejde(format('select ulozit_obchod(%L)', jsonb_build_object('nehnutelnost_id', current_setting('typek.byt')))), 'iná kancelária nezaloží obchod k cudzej ponuke';
end $$;
reset role;

-- ---------------------------------------------------------------- dokumenty (migrácia 153)
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
do $$ declare v bigint := current_setting('typek.o1')::bigint; d jsonb;
begin
  d := obchod_dokumenty(v, jsonb_build_array(
    jsonb_build_object('cesta', '1/' || v || '/a-rezervacna.pdf', 'nazov', 'Rezervačná dohoda.pdf', 'druh', 'rezervacna'),
    jsonb_build_object('cesta', '1/' || v || '/b.pdf', 'nazov', '', 'druh', 'nezmysel'),
    jsonb_build_object('cesta', '1/999/cudzi.pdf', 'nazov', 'cudzí', 'druh', 'ine'),
    jsonb_build_object('cesta', '1/' || v || '/../x.pdf', 'nazov', 'von', 'druh', 'ine')));
  assert jsonb_array_length(d) = 2, 'ostanú len súbory z priečinka obchodu: ' || d::text;
  assert d->0->>'druh' = 'rezervacna' and d->1->>'druh' = 'ine' and d->1->>'nazov' = 'dokument', 'druh a názov ošetrené';
  assert _obchod_subor('1/' || v || '/a.pdf', true), 'maklér obchodu nahráva';
  assert not _obchod_subor('1/' || v || '/pod/a.pdf', true) and not _obchod_subor('2/' || v || '/a.pdf', true), 'len priečinok obchodu';
  -- úprava obchodu dokumenty nezmaže
  perform ulozit_obchod(jsonb_build_object('id', v, 'poznamka', 'x'));
  assert jsonb_array_length((select dokumenty from obchody o where o.id = v)) = 2, 'úprava obchodu dokumenty nezmaže';
end $$;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
do $$ declare v bigint := current_setting('typek.o1')::bigint;
begin
  assert _obchod_subor('1/' || v || '/a.pdf', false), 'kolega so sprístupneným obchodom súbor otvorí';
  assert not _obchod_subor('1/' || v || '/a.pdf', true), 'ale nenahrá ani nezmaže';
  assert not pg_temp.pokus_prejde(format('select obchod_dokumenty(%s, %L)', v, '[]')), 'kolega zoznam dokumentov nezmení';
end $$;
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-0000000000b1","role":"authenticated"}', false);
do $$ declare v bigint := current_setting('typek.o1')::bigint;
begin
  assert not _obchod_subor('1/' || v || '/a.pdf', false), 'iná kancelária súbor neotvorí';
end $$;
reset role;

-- ---------------------------------------------------------------- predaj / prenájom (migrácia 154)
select set_config('request.jwt.claims', '', false);
insert into nehnutelnosti (makler_id, nazov, stav, transakcia, kategoria, typ, cena, obec, okres, historia_cien) values
  ('22222222-2222-2222-2222-222222222222', 'Byt na prenájom', 'aktivne', 'prenajom', 'byty', '2-izbový byt', 550, 'Levoča', 'Levoča', '[]');
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
do $$ declare a bigint; b bigint;
begin
  a := ulozit_obchod(jsonb_build_object('nehnutelnost_id', (select id from nehnutelnosti where nazov = 'Byt na prenájom')));
  assert (select transakcia from obchody where id = a) = 'prenajom', 'prenájom sa preberie z ponuky';
  b := ulozit_obchod('{"nazov":"Mimo ponuky prenájom","transakcia":"prenajom"}');
  assert (select transakcia from obchody where id = b) = 'prenajom', 'pri obchode mimo ponuky sa dá zvoliť';
  perform ulozit_obchod(jsonb_build_object('id', b, 'stav', 'rezervacia'));
  assert (select transakcia from obchody where id = b) = 'prenajom', 'čiastočná úprava transakciu nezmení';
  assert (select transakcia from obchody where id = current_setting('typek.o1')::bigint) = 'predaj', 'predaj ostáva predajom';
end $$;
reset role;

-- ---------------------------------------------------------------- rozšírenie (migrácia 155)
select set_config('request.jwt.claims', '', false);
insert into nehnutelnosti (makler_id, nazov, stav, transakcia, kategoria, typ, cena, obec, okres, historia_cien) values
  ('22222222-2222-2222-2222-222222222222', 'Dom so záhradou', 'aktivne', 'predaj', 'domy', 'Rodinný dom', 250000, 'Levoča', 'Levoča', '[]');
select set_config('typek.dom2', (select id::text from nehnutelnosti where nazov = 'Dom so záhradou'), false);
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
do $$ declare v bigint; n bigint := current_setting('typek.dom2')::bigint;
begin
  v := ulozit_obchod(jsonb_build_object('nehnutelnost_id', n, 'zdroj', 'web', 'cena', '240000'));
  perform set_config('typek.o5', v::text, false);
  assert (select cena_ponuky from obchody where id = v) = 250000, 'ponuková cena sa zapíše z ponuky';
  assert (select zdroj from obchody where id = v) = 'web', 'zdroj kupujúceho';
  assert (select stav from nehnutelnosti where id = n) = 'aktivne', 'pri dohode ponuka ostáva aktívna';
  assert not pg_temp.pokus_prejde(format('select ulozit_obchod(%L)', jsonb_build_object('id', v, 'zdroj', 'nezmysel'))), 'neznámy zdroj';
  perform ulozit_obchod(jsonb_build_object('id', v, 'stav', 'rezervacia', 'rezervacna', true, 'rezervacna_do', (current_date + 3)::text,
    'sprostredkovanie', true, 'sprostredkovanie_do', (current_date + 14)::text));
  assert (select stav from nehnutelnosti where id = n) = 'rezervovane', 'rezervácia → ponuka rezervovaná';
  -- zrušenie s dôvodom vráti ponuku medzi aktívne
  perform ulozit_obchod(jsonb_build_object('id', v, 'stav', 'zruseny', 'dovod_zrusenia', 'uver'));
  assert (select stav from nehnutelnosti where id = n) = 'aktivne', 'zrušený → ponuka znova aktívna';
  assert (select dovod_zrusenia from obchody where id = v) = 'uver', 'dôvod zrušenia uložený';
  perform ulozit_obchod(jsonb_build_object('id', v, 'stav', 'rezervacia'));
  assert (select dovod_zrusenia from obchody where id = v) is null, 'obnovený obchod nemá dôvod zrušenia';
  assert (select stav from nehnutelnosti where id = n) = 'rezervovane', 'obnovený → znova rezervovaná';
end $$;
reset role;
-- pripomienky končiacich dohôd
do $$ declare v bigint := current_setting('typek.o5')::bigint; k int;
begin
  k := upozornit_na_obchody();
  assert (select count(*) from pripomienky where obchod_id = v and druh = 'obchod') = 2, 'rezervačná (o 3 dni) aj sprostredkovanie (o 14 dní)';
  assert exists (select 1 from pripomienky where obchod_id = v and poznamka like 'Rezervačná dohoda končí o 3 dni%' and makler_id = '22222222-2222-2222-2222-222222222222'), 'text a maklér';
  perform upozornit_na_obchody();
  assert (select count(*) from pripomienky where obchod_id = v and druh = 'obchod') = 2, 'v ten istý deň druhýkrát nie';
end $$;
-- sprostredkovanie, ktoré pripomína už zmluva pri ponuke, sa nepripomína dvakrát
update obchody set sprostredkovanie_do = current_date + 3, rezervacna_do = null where id = current_setting('typek.o5')::bigint;
insert into nehnutelnosti_interne (nehnutelnost_id, zmluva, zmluva_do) values (current_setting('typek.dom2')::bigint, true, current_date + 3)
  on conflict (nehnutelnost_id) do update set zmluva = true, zmluva_do = excluded.zmluva_do;
do $$ begin
  perform upozornit_na_obchody();
  assert (select count(*) from pripomienky where obchod_id = current_setting('typek.o5')::bigint) = 2, 'bez duplicity so zmluvou pri ponuke';
end $$;
-- dokončenie: ponuka predaná, otvorené pripomienky obchodu zmiznú
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
select ulozit_obchod(jsonb_build_object('id', current_setting('typek.o5'), 'stav', 'dokonceny'));
reset role;
do $$ begin
  assert (select stav from nehnutelnosti where id = current_setting('typek.dom2')::bigint) = 'predane', 'dokončený → ponuka predaná';
  assert not exists (select 1 from pripomienky where obchod_id = current_setting('typek.o5')::bigint and zrusena is null and hotovo is null), 'pripomienky ukončeného obchodu zmizli';
end $$;

-- ciele: nastaví len administrátor, maklér vidí svoj
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
do $$ begin
  assert not pg_temp.pokus_prejde($q$select ulozit_ciele(2026, '[{"makler_id":"22222222-2222-2222-2222-222222222222","provizia":"999999"}]')$q$), 'maklér si cieľ nenastaví';
end $$;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
select ulozit_ciele(2026, '[{"makler_id":"22222222-2222-2222-2222-222222222222","provizia":"40000","obchody":"12"},{"makler_id":"33333333-3333-3333-3333-333333333333","provizia":"30000"}]');
do $$ begin
  assert (select count(*) from obchody_ciele) = 2, 'administrátor vidí ciele všetkých';
  assert not pg_temp.pokus_prejde($q$select ulozit_ciele(2026, '[{"makler_id":"bbbbbbbb-0000-0000-0000-0000000000b1","provizia":"1"}]')$q$), 'cieľ makléra inej kancelárie';
end $$;
select ulozit_ciele(2026, '[{"makler_id":"33333333-3333-3333-3333-333333333333","provizia":"","obchody":""}]');
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
do $$ begin
  assert (select count(*) from obchody_ciele) = 1 and (select provizia from obchody_ciele) = 40000 and (select obchody from obchody_ciele) = 12, 'maklér vidí len svoj cieľ (Petrov zmazaný)';
end $$;
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-0000000000b1","role":"authenticated"}', false);
do $$ begin assert (select count(*) from obchody_ciele) = 0, 'iná kancelária nevidí ciele'; end $$;
reset role;

-- ---------------------------------------------------------------- právo „obchody“ (migrácia 156)
select set_config('request.jwt.claims', '', false);
update makleri set pristup = array_remove(pristup, 'obchody') where id = '33333333-3333-3333-3333-333333333333';
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
do $$ begin
  assert (select count(*) from obchody) = 0, 'po vypnutí Peter nevidí ani sprístupnený obchod';
  assert not _obchod_subor('1/' || current_setting('typek.o1') || '/a.pdf', false), 'ani jeho dokumenty';
end $$;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
select ulozit_obchod(jsonb_build_object('id', current_setting('typek.o1'), 'zdielane', jsonb_build_array('33333333-3333-3333-3333-333333333333')));
do $$ begin
  assert (select zdielane from obchody where id = current_setting('typek.o1')::bigint) = '{}', 'maklérovi bez obchodov sa sprístupniť nedá';
  assert not pg_temp.pokus_prejde($q$select nastavit_pristup_maklera('33333333-3333-3333-3333-333333333333', array['nezmysel'])$q$), 'neznáme právo';
end $$;
select nastavit_pristup_maklera('33333333-3333-3333-3333-333333333333', array['nehnutelnosti', 'obchody']);
reset role;
do $$ begin assert (select 'obchody' = any(pristup) from makleri where id = '33333333-3333-3333-3333-333333333333'), 'administrátor obchody zapne'; end $$;
-- pripomienka obchodu makléra bez práva príde administrátorovi
update makleri set pristup = array_remove(pristup, 'obchody') where id = '22222222-2222-2222-2222-222222222222';
delete from pripomienky where druh = 'obchod';
update obchody set stav = 'rezervacia', rezervacna_do = current_date + 7, uzavrete = null where id = current_setting('typek.o5')::bigint;
do $$ begin
  perform upozornit_na_obchody();
  assert (select makler_id from pripomienky where obchod_id = current_setting('typek.o5')::bigint and poznamka like 'Rezervačná%') = '11111111-1111-1111-1111-111111111111', 'pripomienku dostane administrátor';
end $$;
-- zmazanie ponuky s obchodom maklérom bez práva prejde (obchod ostane bez ponuky) – auth.uid() = Jana, vnorená zmena sa nestráži
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
delete from nehnutelnosti where id = current_setting('typek.dom2')::bigint;
select set_config('request.jwt.claims', '', false);
do $$ begin assert (select nehnutelnost_id from obchody where id = current_setting('typek.o5')::bigint) is null, 'obchod ostal bez ponuky'; end $$;

-- ---------------------------------------------------------------- odkliky krokov a oznámenie (migrácia 157)
select set_config('request.jwt.claims', '', false);
update makleri set pristup = array_append(pristup, 'obchody') where id = '22222222-2222-2222-2222-222222222222' and not ('obchody' = any(pristup));
insert into nehnutelnosti (makler_id, nazov, stav, transakcia, kategoria, typ, cena, obec, okres, historia_cien) values
  ('22222222-2222-2222-2222-222222222222', 'Byt s krokmi', 'aktivne', 'predaj', 'byty', '2-izbový byt', 99000, 'Levoča', 'Levoča', '[]');
insert into push_odbery (makler_id, endpoint, p256dh, auth) select id, 'https://test/kroky/' || id, 'p', 'a' from makleri on conflict do nothing;
delete from push_fronta;
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
do $$ declare v bigint; r jsonb; n bigint := (select id from nehnutelnosti where nazov = 'Byt s krokmi');
begin
  v := ulozit_obchod(jsonb_build_object('nehnutelnost_id', n));
  perform set_config('typek.o7', v::text, false);
  r := obchod_krok(v, 'navrh_kz', true);
  assert r->'kroky' ? 'navrh_kz' and r->>'stav' = 'zmluvy', 'návrh zmluvy → stav Kúpna zmluva: ' || r::text;
  assert (select stav from nehnutelnosti where id = n) = 'rezervovane', 'ponuka sa rezervovala';
  r := obchod_krok(v, 'odovzdanie', true);
  assert r->>'stav' = 'zmluvy', 'odovzdanie pred katastrom stav neposunie';
  assert not pg_temp.pokus_prejde(format('select obchod_krok(%s, %L, true)', v, 'kupna_cena')), 'kúpna cena až po podpise zmluvy';
  assert not pg_temp.pokus_prejde(format('select obchod_krok(%s, %L, true)', v, 'vklad')), 'vklad až po kúpnej cene';
  assert not pg_temp.pokus_prejde(format('select obchod_krok(%s, %L, true)', v, 'kataster')), 'kataster až po vklade';
  perform obchod_krok(v, 'podpis_kz', true); perform obchod_krok(v, 'kupna_cena', true);
  assert not pg_temp.pokus_prejde(format('select obchod_krok(%s, %L, false)', v, 'podpis_kz')), 'podpis sa nedá zrušiť, kým je vyplatená cena';
  r := obchod_krok(v, 'vklad', true);
  assert r->>'stav' = 'kataster', 'vklad → Kataster';
  r := obchod_krok(v, 'kataster', true);
  assert not pg_temp.pokus_prejde(format('select obchod_krok(%s, %L, false)', v, 'vklad')), 'vklad sa nedá zrušiť, kým je rozhodnutie katastra';
  assert r->>'stav' = 'odovzdanie', 'rozhodnutie katastra pri už odovzdanej → Odovzdanie';
  r := obchod_krok(v, 'navrh_kz', false);
  assert not (r->'kroky' ? 'navrh_kz') and r->>'stav' = 'odovzdanie', 'zrušený návrh fázu nevráti, kým je odovzdané a rozhodnuté';
  r := obchod_krok(v, 'kataster', false);
  assert r->>'stav' = 'kataster', 'zrušené rozhodnutie katastra → späť na Kataster: ' || (r->>'stav');
  r := obchod_krok(v, 'vklad', false);
  assert r->>'stav' = 'zmluvy', 'zrušený vklad → späť na Kúpnu zmluvu: ' || (r->>'stav');
  perform obchod_krok(v, 'kupna_cena', false); perform obchod_krok(v, 'odovzdanie', false);
  r := obchod_krok(v, 'podpis_kz', false);
  assert r->>'stav' = 'dohoda' and r->'kroky' = '{}'::jsonb, 'bez krokov → späť na Dohodu: ' || (r->>'stav');
  -- kroky pred AML (migrácia 162): rezervačná dohoda a financovanie posúvajú fázu, dohoda o sprostredkovaní nie
  r := obchod_krok(v, 'rezervacna', true);
  assert (r->>'rezervacna')::boolean and r->>'rezervacna_datum' is not null and r->>'stav' = 'rezervacia', 'rezervačná dohoda → Rezervácia: ' || (r->>'stav');
  r := obchod_krok(v, 'fin_hotove', true);
  assert r->'kroky' ? 'fin_hotove' and r->>'stav' = 'financovanie', 'financovanie vyriešené → Financovanie';
  r := obchod_krok(v, 'sprostredkovanie', false);
  assert not (r->>'sprostredkovanie')::boolean and r->>'stav' = 'financovanie', 'dohoda o sprostredkovaní fázu nemení';
  r := obchod_krok(v, 'sprostredkovanie', true);
  r := obchod_krok(v, 'fin_hotove', false);
  assert r->>'stav' = 'rezervacia', 'zrušené financovanie → späť na Rezerváciu';
  r := obchod_krok(v, 'rezervacna', false);
  assert not (r->>'rezervacna')::boolean and r->>'stav' = 'dohoda', 'zrušená rezervačná → späť na Dohodu';
  perform obchod_krok(v, 'podpis_kz', true); perform obchod_krok(v, 'kupna_cena', true); perform obchod_krok(v, 'vklad', true); perform obchod_krok(v, 'odovzdanie', true);
  r := obchod_krok(v, 'kataster', true);
  assert r->>'stav' = 'odovzdanie', 'znova odkliknuté → Odovzdanie';
  assert not pg_temp.pokus_prejde(format('select obchod_krok(%s, %L, true)', v, 'nezmysel')), 'neznámy krok';
end $$;
-- Peter (bez práva k obchodu) nič neodklikne
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
do $$ begin
  assert not pg_temp.pokus_prejde(format('select obchod_krok(%s, %L, true)', current_setting('typek.o7'), 'recenzia')), 'cudzí maklér neodklikne';
end $$;
-- úspešné uzavretie → chat a upozornenie kolegom (nie tomu, kto uzavrel)
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
select ulozit_obchod(jsonb_build_object('id', current_setting('typek.o7'), 'stav', 'dokonceny'));
do $$ begin
  assert not pg_temp.pokus_prejde(format('select obchod_krok(%s, %L, true)', current_setting('typek.o7'), 'recenzia')), 'uzavretý obchod sa neodkliká';
end $$;
reset role;
do $$ begin
  assert (select count(*) from spravy where kluc = 'obchod:' || current_setting('typek.o7')) = 1, 'správa v tímovom chate';
  assert (select text from spravy where kluc = 'obchod:' || current_setting('typek.o7')) like '🎉 Jana úspešne uzavrela obchod: Byt s krokmi!%', 'text správy: ' || (select text from spravy where kluc = 'obchod:' || current_setting('typek.o7'));
  assert (select count(*) from push_fronta where titul = '🎉 Úspešne uzavretý obchod' and makler_id = '22222222-2222-2222-2222-222222222222') = 0, 'tomu, kto uzavrel, nie';
  assert (select count(*) from push_fronta where titul = '🎉 Úspešne uzavretý obchod' and makler_id = '11111111-1111-1111-1111-111111111111') = 1, 'kolegovi áno';
  -- Peter má v tomto teste len Nehnuteľnosti a Obchody (bez chatu) → upozornenie z chatu nedostane
  assert (select count(*) from push_fronta where titul = '🎉 Úspešne uzavretý obchod' and makler_id = '33333333-3333-3333-3333-333333333333') = 0, 'kolega bez chatu nie';
  assert not exists (select 1 from push_fronta where titul = '🎉 Úspešne uzavretý obchod' and makler_id = 'bbbbbbbb-0000-0000-0000-0000000000b1'), 'inej kancelárii nie';
end $$;
-- prenájom: vklad a kataster sa nepoužívajú, odovzdanie hneď posunie stav
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
do $$ declare v bigint; r jsonb;
begin
  v := ulozit_obchod('{"nazov":"Prenájom s krokmi","transakcia":"prenajom"}');
  assert not pg_temp.pokus_prejde(format('select obchod_krok(%s, %L, true)', v, 'vklad')), 'pri prenájme bez vkladu';
  r := obchod_krok(v, 'odovzdanie', true);
  assert r->>'stav' = 'odovzdanie', 'prenájom: odovzdanie → Odovzdanie';
end $$;
reset role;

-- ---------------------------------------------------------------- termíny, lehota katastra, AML (migrácia 158)
select set_config('request.jwt.claims', '', false);
delete from pripomienky where druh = 'obchod';
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
do $$ declare v bigint; r jsonb; u udalosti;
begin
  v := ulozit_obchod('{"nazov":"Byt s lehotou","kupujuci_meno":"Eva"}');
  perform set_config('typek.o8', v::text, false);
  r := obchod_krok(v, 'aml', true);
  assert r->'kroky' ? 'aml' and r->>'stav' = 'dohoda', 'AML odkliknuté, stav sa neposunie';
  assert not pg_temp.pokus_prejde(format('select obchod_vklad(%s, current_date, false)', v)), 'lehota až po odkliknutí vkladu';
  perform obchod_krok(v, 'podpis_kz', true); perform obchod_krok(v, 'kupna_cena', true);
  perform obchod_krok(v, 'vklad', true);
  r := obchod_vklad(v, current_date - 30, false);
  assert r->'kroky'->>'vklad' = to_char(current_date - 30, 'YYYY-MM-DD') and not (r->>'vklad_rychly')::boolean, 'dátum podania a 30 dní';
  -- termín podpisu: udalosť v kalendári makléra s pripomienkami
  r := obchod_termin(v, 'podpis_kz', date_trunc('hour', now()) + interval '2 days', 'Notár Novák');
  select * into u from udalosti where id = (r->'terminy'->'podpis_kz'->>'udalost_id')::bigint;
  assert u.makler_id = '22222222-2222-2222-2222-222222222222' and u.typ = 'podpis' and u.miesto = 'Notár Novák' and u.nazov like '✍️ Podpis kúpnej zmluvy – Byt s lehotou', 'udalosť v kalendári: ' || coalesce(u.nazov, '-');
  assert (select count(*) from pripomienky where udalost_id = u.id and zrusena is null) = 2, 'pripomenie sa deň vopred aj ráno';
  -- presun termínu upraví tú istú udalosť
  r := obchod_termin(v, 'podpis_kz', date_trunc('hour', now()) + interval '3 days', 'Notár Novák');
  assert (r->'terminy'->'podpis_kz'->>'udalost_id')::bigint = u.id, 'tá istá udalosť';
  assert (select zaciatok from udalosti where id = u.id) = date_trunc('hour', now()) + interval '3 days', 'presunutý čas';
  assert not pg_temp.pokus_prejde(format('select obchod_termin(%s, %L, now() + interval ''1 day'', null)', v, 'vklad')), 'termín len pri podpise a odovzdaní';
  r := obchod_termin(v, 'odovzdanie', date_trunc('hour', now()) + interval '5 days', null);
  perform set_config('typek.u_odovzd', r->'terminy'->'odovzdanie'->>'udalost_id', false);
  -- zrušenie termínu podpisu
  r := obchod_termin(v, 'podpis_kz', null, null);
  assert not (r->'terminy' ? 'podpis_kz'), 'termín zrušený';
  assert not exists (select 1 from udalosti where id = u.id), 'zrušenú udalosť maklér v kalendári už nevidí';
  perform set_config('typek.u_podpis', u.id::text, false);
end $$;
reset role;
do $$ begin assert (select zrusene from udalosti where id = current_setting('typek.u_podpis')::bigint) is not null, 'udalosť zrušená aj v kalendári'; end $$;
set role authenticated;
-- administrátor zadá termín za Janu → udalosť je Janina, administrátor účastník
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
do $$ declare r jsonb; u udalosti;
begin
  r := obchod_termin(current_setting('typek.o8')::bigint, 'podpis_kz', date_trunc('hour', now()) + interval '4 days', null);
  select * into u from udalosti where id = (r->'terminy'->'podpis_kz'->>'udalost_id')::bigint;
  assert u.makler_id = '22222222-2222-2222-2222-222222222222' and u.ucastnici = array['11111111-1111-1111-1111-111111111111']::uuid[], 'udalosť makléra, admin účastník';
end $$;
reset role;
-- lehota katastra: dnes uplýva (30 dní)
do $$ begin
  perform upozornit_na_obchody();
  assert exists (select 1 from pripomienky where obchod_id = current_setting('typek.o8')::bigint and poznamka like 'Dnes uplýva lehota katastra%'), 'dnes uplýva lehota';
end $$;
-- autorizovaná zmluva + elektronicky = 20 dní; podané pred 23 dňami → 3 dni po lehote
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
select obchod_vklad(current_setting('typek.o8')::bigint, current_date - 23, true);
reset role;
do $$ begin
  assert not exists (select 1 from pripomienky where obchod_id = current_setting('typek.o8')::bigint and poznamka like '%lehota katastra%' and zrusena is null), 'zmena dátumu zruší staré pripomienky lehoty';
  perform upozornit_na_obchody();
  assert exists (select 1 from pripomienky where obchod_id = current_setting('typek.o8')::bigint and poznamka like 'Uplynula lehota katastra (%, pred 3 dni)%' and zrusena is null), 'uplynula pred 3 dňami (20-dňová lehota)';
end $$;
-- po odkliknutí rozhodnutia katastra sa už nepripomína
update obchody set kroky = kroky || '{"kataster":"2026-11-29"}' where id = current_setting('typek.o8')::bigint;
delete from pripomienky where obchod_id = current_setting('typek.o8')::bigint;
do $$ begin
  perform upozornit_na_obchody();
  assert not exists (select 1 from pripomienky where obchod_id = current_setting('typek.o8')::bigint), 'po rozhodnutí katastra nič';
end $$;
-- zrušený obchod zruší budúce termíny v kalendári
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
select ulozit_obchod(jsonb_build_object('id', current_setting('typek.o8'), 'stav', 'zruseny', 'dovod_zrusenia', 'kupujuci'));
reset role;
do $$ begin
  assert (select zrusene from udalosti where id = current_setting('typek.u_odovzd')::bigint) is not null, 'termín odovzdania zrušený';
end $$;
