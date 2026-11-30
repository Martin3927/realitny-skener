-- Databázový test: podpis na diaľku – založenie, práva, nahratie PDF, stránka podpisujúceho, kód, podpis, dokončenie, overenie pravosti.
\set ON_ERROR_STOP on
\set JANA '22222222-2222-2222-2222-222222222222'
insert into nehnutelnosti (makler_id, nazov, stav, transakcia, kategoria, typ, cena, obec, okres, ulica, historia_cien)
values (:'JANA', 'Byt Podpis', 'aktivne', 'predaj', 'byty', '3-izbový byt', 129000, 'Levoča', 'Levoča', 'Nová', '[]');
select id as byt from nehnutelnosti where nazov = 'Byt Podpis' \gset
insert into nehnutelnosti_interne (nehnutelnost_id, majitel_meno, majitel_telefon, majitel_email) values (:byt, 'Ján Majiteľ', '0905 111 222', 'jan@example.sk');
select set_config('typek.byt', :'byt', false);

-- Jana pošle dohodu na podpis dvom spoluvlastníkom
begin;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', true);
do $$ declare r jsonb;
begin
  -- chyby vo vstupe
  begin perform podpis_novy(jsonb_build_object('nehnutelnost_id', current_setting('typek.byt'), 'nazov', 'Dohoda', 'strany', '[]'::jsonb)); assert false, 'bez podpisujúcich'; exception when raise_exception then null; end;
  begin perform podpis_novy(jsonb_build_object('nehnutelnost_id', current_setting('typek.byt'), 'nazov', 'Dohoda', 'strany', jsonb_build_array(jsonb_build_object('meno', 'Ján Majiteľ', 'email', 'zly-email')))); assert false, 'zlý e-mail'; exception when raise_exception then null; end;
  begin perform podpis_novy(jsonb_build_object('nehnutelnost_id', current_setting('typek.byt'), 'nazov', 'Dohoda', 'strany', jsonb_build_array(
    jsonb_build_object('meno', 'Ján Majiteľ', 'email', 'jan@example.sk'), jsonb_build_object('meno', 'Eva Majiteľová', 'email', 'JAN@example.sk')))); assert false, 'rovnaký e-mail'; exception when raise_exception then null; end;
  begin perform podpis_novy(jsonb_build_object('nazov', 'Dohoda', 'strany', jsonb_build_array(jsonb_build_object('meno', 'Ján Majiteľ', 'email', 'jan@example.sk')))); assert false, 'bez ponuky aj obchodu'; exception when raise_exception then null; end;

  r := podpis_novy(jsonb_build_object('nehnutelnost_id', current_setting('typek.byt'), 'druh', 'sprostredkovanie', 'nazov', 'Dohoda o sprostredkovaní – Byt Podpis',
    'sprava', 'Dobrý deň, posielam dohodu na podpis.', 'strany', jsonb_build_array(
      jsonb_build_object('meno', 'Ján Majiteľ', 'email', 'Jan@Example.sk ', 'telefon', '0905 111 222'),
      jsonb_build_object('meno', 'Eva Majiteľová', 'email', 'eva@example.sk'))));
  assert r ->> 'stav' = 'priprava', 'v príprave, kým nie je PDF';
  assert r ->> 'druh' = 'sprostredkovanie', 'druh';
  assert jsonb_array_length(r -> 'strany') = 2, 'dvaja podpisujúci';
  assert r -> 'strany' -> 0 ->> 'email' = 'jan@example.sk', 'e-mail očistený';
  assert r ->> 'subor' = r ->> 'kancelaria_id' || '/' || (r ->> 'token') || '/dokument.pdf', 'cesta k PDF';
  assert r ->> 'kod' ~ '^[A-HJ-NP-Z2-9]{8}$', 'kód pravosti';
  perform set_config('typek.pid', r ->> 'id', false);
  perform set_config('typek.subor', r ->> 'subor', false);
  perform set_config('typek.t1', r -> 'strany' -> 0 ->> 'token', false);
  perform set_config('typek.t2', r -> 'strany' -> 1 ->> 'token', false);
  -- bez nahratého PDF sa neodošle
  begin perform podpis_odoslat((r ->> 'id')::bigint); assert false, 'odoslané bez PDF'; exception when raise_exception then null; end;
  -- nahrať smie len do svojej cesty a len dokument.pdf
  assert _podpis_subor(r ->> 'subor', true), 'Jana smie nahrať PDF';
  assert not _podpis_subor(replace(r ->> 'subor', 'dokument.pdf', 'iny.pdf'), true), 'iný názov súboru';
end $$;
commit;

-- Peter (iný maklér) podpis nevidí, nezruší a k cudzej ponuke nový nezaloží
begin;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', true);
do $$ begin
  assert (select count(*) from podpisy) = 0, 'Peter vidí cudzí podpis';
  assert podpis_detail(current_setting('typek.pid')::bigint) is null, 'Peter vidí detail';
  assert not _podpis_subor(current_setting('typek.subor'), true), 'Peter by nahral PDF';
  begin perform podpis_zrusit(current_setting('typek.pid')::bigint); assert false, 'Peter zrušil'; exception when raise_exception then null; end;
  begin perform podpis_novy(jsonb_build_object('nehnutelnost_id', current_setting('typek.byt'), 'nazov', 'X', 'strany', jsonb_build_array(jsonb_build_object('meno', 'Ján Majiteľ', 'email', 'jan@example.sk')))); assert false, 'Peter k cudzej ponuke'; exception when insufficient_privilege then null; end;
end $$;
commit;

-- PDF je nahraté (náhrada za úložisko) → odoslanie
insert into storage.objects (bucket_id, name) values ('podpisy', current_setting('typek.subor'));
begin;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', true);
do $$ declare r jsonb;
begin
  r := podpis_odoslat(current_setting('typek.pid')::bigint);
  assert r ->> 'stav' = 'caka' and r ->> 'odoslane' is not null, 'čaká na podpisy';
  assert not _podpis_subor(current_setting('typek.subor'), true), 'po odoslaní sa PDF nedá prepísať ani zmazať';
  assert jsonb_array_length(podpisy_zoznam(current_setting('typek.byt')::bigint, null)) = 1, 'v zozname pri ponuke';
end $$;
commit;

-- stránka podpisujúceho bez prihlásenia
begin;
set local role anon;
select set_config('request.headers', '{"x-forwarded-for":"203.0.113.7, 10.0.0.1","user-agent":"Testovací mobil"}', true);
do $$ declare r jsonb; x jsonb;
begin
  assert podpis_info('zly') is null and podpis_info(repeat('a', 48)) is null, 'neplatný odkaz';
  r := podpis_info(current_setting('typek.t1'));
  assert r ->> 'nazov' like 'Dohoda o sprostredkovaní%', 'názov';
  assert r -> 'ja' ->> 'meno' = 'Ján Majiteľ' and r -> 'ja' ->> 'email' = 'j***@e***.sk', 'e-mail skrytý';
  assert r ->> 'subor' = current_setting('typek.subor'), 'cesta k PDF';
  assert jsonb_array_length(r -> 'ostatni') = 1 and r -> 'ostatni' -> 0 ->> 'meno' = 'Eva Majiteľová', 'ostatní';
  assert r ? 'kod' and r ->> 'kod' is null, 'kód pravosti až po podpise';
  assert _podpis_subor(current_setting('typek.subor'), false), 'PDF sa dá prečítať s kľúčom';
  -- bez kódu sa podpísať nedá
  x := podpis_podpisat(current_setting('typek.t1'), '123456', 'data:image/png;base64,' || repeat('A', 300), true);
  assert x ->> 'chyba' like 'Najprv si nechajte poslať%', 'bez kódu';
end $$;
commit;
do $$ begin assert (select otvorene is not null from podpisy_strany where token = current_setting('typek.t1')), 'otvorenie zapísané'; end $$;
do $$ begin assert (select ip from podpisy_zaznam where udalost = 'otvorene') = '203.0.113.7', 'IP otvorenia'; end $$;

-- kód (ako ho uloží funkcia podpis): obmedzenie 1 za minútu
do $$ declare r jsonb; t text := current_setting('typek.t1');
begin
  r := _podpis_kod_ulozit(t, encode(extensions.digest(t || ':123456', 'sha256'), 'hex'), '203.0.113.7', 'Testovací mobil');
  assert (r ->> 'ok')::boolean and r ->> 'email' = 'jan@example.sk', 'kód uložený, e-mail pre funkciu';
  r := _podpis_kod_ulozit(t, 'x', null, null);
  assert r ->> 'chyba' like 'Kód sme poslali pred chvíľou%', 'druhý kód hneď nie';
end $$;

-- zlý kód, zlé podpisy, potom správny
begin;
set local role anon;
select set_config('request.headers', '{"x-forwarded-for":"203.0.113.7","user-agent":"Testovací mobil"}', true);
do $$ declare x jsonb; t text := current_setting('typek.t1'); png text := 'data:image/png;base64,' || repeat('A', 300);
begin
  x := podpis_podpisat(t, '123456', png, false);
  assert x ->> 'chyba' like 'Potvrďte%', 'bez súhlasu';
  x := podpis_podpisat(t, '123456', 'data:image/png;base64,AA==', true);
  assert x ->> 'chyba' like 'Podpíšte sa%', 'prázdny podpis';
  x := podpis_podpisat(t, '654321', png, true);
  assert x ->> 'chyba' like 'Kód nie je správny%zostáva 4%', 'zlý kód: ' || (x ->> 'chyba');
  x := podpis_podpisat(t, '123 456', png, true);
  assert (x ->> 'ok')::boolean and not (x ->> 'vsetci')::boolean, 'podpísané, ešte nie všetci';
  x := podpis_podpisat(t, '123456', png, true);
  assert x ->> 'chyba' = 'Dokument ste už podpísali.', 'druhýkrát nie';
end $$;
commit;
do $$ begin
  assert (select kod_pokusy from podpisy_strany where token = current_setting('typek.t1')) = 1, 'zlý pokus sa zapísal aj napriek chybe';
  assert (select ip = '203.0.113.7' and zariadenie = 'Testovací mobil' and podpisane is not null from podpisy_strany where token = current_setting('typek.t1')), 'IP a zariadenie podpisu';
  assert (select count(*) from pripomienky where podpis_id = current_setting('typek.pid')::bigint and poznamka like '✍️ Ján Majiteľ podpísal(a)%ešte 1 z 2%') = 1, 'zvonček maklérke';
  assert (select count(*) from _podpisy_na_dokoncenie()) = 0, 'ešte nie všetci';
end $$;

-- druhá podpisujúca: 5 zlých pokusov zablokuje kód
do $$ declare t text := current_setting('typek.t2'); x jsonb; i int;
begin
  perform _podpis_kod_ulozit(t, encode(extensions.digest(t || ':111111', 'sha256'), 'hex'), null, null);
  for i in 1..5 loop x := podpis_podpisat(t, '000000', 'data:image/png;base64,' || repeat('A', 300), true); end loop;
  x := podpis_podpisat(t, '111111', 'data:image/png;base64,' || repeat('A', 300), true);
  assert x ->> 'chyba' like '%priveľakrát%', 'blokované po 5 pokusoch';
  -- nový kód (o minútu neskôr)
  update podpisy_strany set kod_posledny = now() - interval '2 minutes' where token = t;
  perform _podpis_kod_ulozit(t, encode(extensions.digest(t || ':222222', 'sha256'), 'hex'), null, null);
  update podpisy_strany set kod_plati_do = now() - interval '1 second' where token = t;
  x := podpis_podpisat(t, '222222', 'data:image/png;base64,' || repeat('A', 300), true);
  assert x ->> 'chyba' like 'Kód už neplatí%', 'vypršaný kód';
  update podpisy_strany set kod_plati_do = now() + interval '5 minutes' where token = t;
  x := podpis_podpisat(t, '222222', 'data:image/png;base64,' || repeat('B', 300), true);
  assert (x ->> 'ok')::boolean and (x ->> 'vsetci')::boolean, 'podpísali všetci';
  assert (select count(*) from _podpisy_na_dokoncenie()) = 1, 'čaká na dokončenie';
end $$;

-- dokončenie (ako ho spraví funkcia podpis): PDF k ponuke, dohoda podpísaná, zvonček
do $$ declare r jsonb; d jsonb;
begin
  d := _podpis_na_dokoncenie(current_setting('typek.pid')::bigint);
  assert (d ->> 'vsetci')::boolean and jsonb_array_length(d -> 'strany') = 2, 'podklady na PDF';
  assert d -> 'strany' -> 0 ? 'podpis' and not (d -> 'strany' -> 0 ? 'kod_hash'), 'podpisy bez kódu';
  r := _podpis_dokoncene(current_setting('typek.pid')::bigint, jsonb_build_object('subor', current_setting('typek.subor') || '-podpisany',
    'odtlacok', repeat('b', 64), 'odtlacok_povodny', repeat('a', 64), 'stran', 3, 'velkost', 12345,
    'ponuka_cesta', '22222222-2222-2222-2222-222222222222/podpisane-x.pdf'));
  assert r ->> 'stav' = 'podpisane' and r ->> 'odtlacok' = repeat('a', 64), 'podpísané';
  assert (select zmluva and zmluva_od = current_date from nehnutelnosti_interne where nehnutelnost_id = current_setting('typek.byt')::bigint), 'dohoda v ponuke je podpísaná';
  assert (select dokumenty -> -1 ->> 'druh' = 'dohoda' and dokumenty -> -1 ->> 'cesta' like '%podpisane-x.pdf' from nehnutelnosti_interne where nehnutelnost_id = current_setting('typek.byt')::bigint), 'PDF v dokumentoch ponuky';
  assert (select count(*) from pripomienky where podpis_id = current_setting('typek.pid')::bigint and poznamka like '✅%podpísali všetci%') = 1, 'zvonček: hotovo';
  assert (select count(*) from pripomienky where podpis_id = current_setting('typek.pid')::bigint and poznamka like '✍️%' and hotovo is null) = 0, 'staré podpisové zvončeky vybavené';
  -- druhé dokončenie nič nezdvojí
  perform _podpis_dokoncene(current_setting('typek.pid')::bigint, '{}');
  assert (select jsonb_array_length(dokumenty) from nehnutelnosti_interne where nehnutelnost_id = current_setting('typek.byt')::bigint) = 1, 'nezdvojené';
end $$;

-- po podpise: zrušiť sa nedá, overenie pravosti kódom
begin;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', true);
do $$ begin begin perform podpis_zrusit(current_setting('typek.pid')::bigint); assert false, 'zrušený podpísaný'; exception when raise_exception then null; end; end $$;
commit;
select set_config('typek.kod', (select kod from podpisy where id = current_setting('typek.pid')::bigint), false);
begin;
set local role anon;
do $$ declare k text := current_setting('typek.kod'); r jsonb;
begin
  r := podpis_overit(lower(left(k, 4)) || '-' || right(k, 4));
  assert r ->> 'odtlacok' = repeat('b', 64), 'overenie podľa kódu (malé písmená, pomlčka)';
  assert r -> 'strany' -> 0 ->> 'iniciály' = 'J. M.', 'len iniciály';
  assert podpis_overit('ZZZZZZZZ') is null, 'neznámy kód';
  r := podpis_info(current_setting('typek.t1'));
  assert r ->> 'stav' = 'podpisane' and r ->> 'podpisany_subor' is not null and r ->> 'kod' = k, 'stránka po podpise ukáže PDF a kód';
end $$;
commit;

-- obchod: rezervačná dohoda kupujúcemu, zrušenie zruší odkazy
insert into obchody (kancelaria_id, nehnutelnost_id, makler_id, nazov, stav, transakcia) values (1, :byt, :'JANA', 'Obchod Podpis', 'rezervacia', 'predaj');
select id as obch from obchody where nazov = 'Obchod Podpis' \gset
select set_config('typek.obch', :'obch', false);
update makleri set pristup = array_append(coalesce(pristup, '{}'), 'obchody') where id = :'JANA' and not ('obchody' = any(coalesce(pristup, '{}')));
begin;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', true);
do $$ declare r jsonb;
begin
  r := podpis_novy(jsonb_build_object('obchod_id', current_setting('typek.obch'), 'druh', 'rezervacna', 'nazov', 'Rezervačná dohoda',
    'strany', jsonb_build_array(jsonb_build_object('meno', 'Karol Kupec', 'email', 'karol@example.sk'))));
  assert (r ->> 'obchod_id')::bigint = current_setting('typek.obch')::bigint and r ->> 'nehnutelnost_id' is null, 'rezervačná patrí k obchodu';
  perform set_config('typek.pid2', r ->> 'id', false);
  perform set_config('typek.t3', r -> 'strany' -> 0 ->> 'token', false);
end $$;
commit;
insert into storage.objects (bucket_id, name) select 'podpisy', subor from podpisy where id = current_setting('typek.pid2')::bigint;
begin;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', true);
do $$ declare r jsonb;
begin
  perform podpis_odoslat(current_setting('typek.pid2')::bigint);
  assert jsonb_array_length(podpisy_zoznam(null, current_setting('typek.obch')::bigint)) = 1, 'v zozname pri obchode';
  r := podpis_zrusit(current_setting('typek.pid2')::bigint);
  assert r ->> 'stav' = 'zrusene', 'zrušené';
end $$;
commit;
do $$ begin
  assert (_podpis_kod_ulozit(current_setting('typek.t3'), 'x', null, null)) ->> 'chyba' like 'Podpisovanie bolo zrušené%', 'zrušený odkaz';
  assert (podpis_podpisat(current_setting('typek.t3'), '1', 'x', true)) ->> 'chyba' like 'Podpisovanie bolo zrušené%', 'zrušený podpis';
end $$;

-- dokončenie rezervačnej pri obchode zapíše dohodu do obchodu
do $$ declare r jsonb; t text;
begin
  r := (select _podpis_json(p) from podpisy p where id = current_setting('typek.pid2')::bigint);
  update podpisy set stav = 'caka', zrusene = null where id = current_setting('typek.pid2')::bigint;
  update podpisy_strany set podpisane = now(), podpis = 'data:image/png;base64,AAAA' where podpis_id = current_setting('typek.pid2')::bigint;
  perform _podpis_dokoncene(current_setting('typek.pid2')::bigint, jsonb_build_object('subor', 'x', 'obchod_cesta', '1/' || current_setting('typek.obch') || '/podpisane.pdf'));
  assert (select rezervacna and rezervacna_datum = current_date and dokumenty -> -1 ->> 'druh' = 'rezervacna' from obchody where id = current_setting('typek.obch')::bigint), 'rezervačná podpísaná v obchode';
end $$;
select 'podpis na diaľku: OK';
