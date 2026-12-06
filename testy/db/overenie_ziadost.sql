-- Overenie: žiadosť z portálu, pripomienka pred koncom platnosti, počítadlo, pečať na webe (migrácia 187).
\set ON_ERROR_STOP on
insert into nastavenia (kluc, hodnota) values ('preverenia_portal', 'true') on conflict (kluc) do update set hodnota = 'true';

-- A) žiadosť z portálu (overenie formulára = výpočet ako v prehliadači)
create function pg_temp.ov() returns jsonb language plpgsql as $$
declare ts bigint := extract(epoch from now())::bigint; n int := (random() * 2000000000)::int;
begin
  loop
    n := n + 1;
    exit when left(encode(extensions.digest('typek1|portal-overenie|overenie|' || ts || '|' || n, 'sha256'), 'hex'), 4) = '0000';
  end loop;
  return jsonb_build_object('ts', ts::text, 'n', n::text);
end $$;
do $$ declare p preverenia; begin
  assert has_function_privilege('anon', 'portal_ziadost_overenie(text,text,text,text,jsonb,jsonb)', 'execute'), 'anonym nemôže poslať žiadosť';
  assert portal_ziadost_overenie('makler', '  Eva   Testová ', '0905 111 222', 'EVA@test.sk',
    '{"kancelaria":"RK Test","web":"evatestova.sk","oblast":"Levoča","sprava":"Chcem pečať"}', pg_temp.ov()) = 'ok';
  select * into p from preverenia where nazov = 'Eva Testová';
  assert p.id is not null and p.stav = 'ziadost' and p.druh = 'makler' and p.zdroj = 'formulár na portáli', 'žiadosť sa nezapísala';
  assert p.email = 'eva@test.sk' and p.web = 'https://evatestova.sk' and p.kancelaria_text = 'RK Test' and p.oblast = 'Levoča', 'údaje žiadosti: ' || row_to_json(p)::text;
  assert p.telefon is not null and p.poznamky like '%Chcem pečať%' and p.cena = 79, 'telefón / správa / cena';
  assert exists (select 1 from pripomienky where poznamka like '🏅 Nová žiadosť o overenie: Eva Testová (maklér)%'), 'správca nedostal pripomienku';
  -- tá istá žiadosť druhýkrát sa nezdvojí
  perform portal_ziadost_overenie('makler', 'Eva Testová', '0905 111 222', 'eva@test.sk', null, pg_temp.ov());
  assert (select count(*) from preverenia where nazov = 'Eva Testová') = 1, 'zdvojená žiadosť';
  -- med (pasca na roboty) nič nezapíše
  perform portal_ziadost_overenie('kancelaria', 'Robot RK', null, 'r@r.sk', null, '{"med":"x"}');
  assert not exists (select 1 from preverenia where nazov = 'Robot RK'), 'robot prešiel';
end $$;
do $$ begin
  perform portal_ziadost_overenie('makler', 'Zlý Mail', null, 'nie-je-mail', null, pg_temp.ov());
  assert false, 'zlý e-mail prešiel';
exception when sqlstate '22023' then null; end $$;
do $$ begin
  perform portal_ziadost_overenie('makler', 'Bez Kontaktu', null, null, null, pg_temp.ov());
  assert false, 'žiadosť bez kontaktu prešla';
exception when sqlstate '22023' then null; end $$;

-- B) pripomienka 30 a 7 dní pred koncom platnosti
insert into preverenia (id, druh, nazov, makler_id, stav) overriding system value values (9201, 'makler', 'Jana Nováková', '22222222-2222-2222-2222-222222222222', 'schvalene');
insert into preverenia_platby (preverenie_id, suma, obdobie_od, obdobie_do) values (9201, 79, current_date - 345, current_date + 20);
delete from pripomienky;
do $$ begin
  assert (select stav = 'aktivne' and platne_do = current_date + 20 from preverenia where id = 9201), 'príprava: platnosť';
  assert _preverenia_koniec() = 1, 'pripomienka 30 dní';
  assert exists (select 1 from pripomienky where poznamka like '🏅 Pečať Overený maklér – Jana Nováková končí o 20 dní%'), 'text pripomienky';
  assert _preverenia_koniec() = 0, 'pripomienka sa opakuje';
  update preverenia set platne_do = current_date + 5 where id = 9201;
  assert _preverenia_koniec() = 1, 'pripomienka 7 dní';
  assert _preverenia_koniec() = 0, 'pripomienka 7 dní sa opakuje';
  update preverenia set platne_do = current_date + 300 where id = 9201;
  perform _preverenia_koniec();
  assert (select koniec_pripomenuty is null from preverenia where id = 9201), 'po predĺžení sa pripomienka nevynulovala';
end $$;

-- C) počítadlo záujmu
set role anon;
select portal_pv_udalost('m:22222222-2222-2222-2222-222222222222', 'rozbalenie');
select portal_pv_udalost('m:22222222-2222-2222-2222-222222222222', 'rozbalenie');
select portal_pv_udalost('m:22222222-2222-2222-2222-222222222222', 'kontakt');
select portal_pv_udalost('m:33333333-3333-3333-3333-333333333333', 'rozbalenie');
select portal_pv_udalost('k:neexistuje', 'kontakt');
select portal_pv_udalost('hocico', 'hocico');
do $$ begin
  perform 1 from preverenia_statistika;
  assert false, 'anonym číta štatistiku';
exception when insufficient_privilege then null; end $$;
reset role;
do $$ begin
  assert (select rozbalenia = 2 and kontakty = 1 from preverenia_statistika where preverenie_id = 9201 and den = current_date), 'počítadlo';
  assert (select count(*) from preverenia_statistika) = 1, 'počítadlo pre neovereného';
end $$;

-- D) pečať na webe: neznáma adresa nič
do $$ begin assert web_pecat('neexistuje-xyz') is null, 'pečať pre neznámy web'; end $$;

-- 188: miesta z poľa „Kde pôsobí“ (súradnice z tabuľky lokality) a ich posielanie portálu
update preverenia set oblast = 'Spišská Nová Ves,  Levoča a okres Poprad; Neexistujovce' where id = 9201;
do $$ declare j jsonb; begin
  assert (select jsonb_array_length(miesta) = 3 and miesta->0->>'n' = 'Spišská Nová Ves' and (miesta->1->>'lat')::numeric between 48 and 50 from preverenia where id = 9201), 'miesta z oblasti';
  j := portal_preverenia()->'makleri'->'22222222-2222-2222-2222-222222222222';
  assert jsonb_array_length(j->'miesta') = 3 and j->>'oblast' like 'Spišská Nová Ves, Levoča%', 'miesta na portáli: ' || coalesce(j::text, 'null');
  update preverenia set oblast = null where id = 9201;
  assert (select miesta = '[]'::jsonb from preverenia where id = 9201), 'miesta sa po zmazaní oblasti nevyprázdnili';
end $$;

-- 189: Ozvite sa mi, podnet, automatická odpoveď, odkaz na pečať
create function pg_temp.ov2(a text, z text) returns jsonb language plpgsql as $$
declare ts bigint := extract(epoch from now())::bigint; n int := (random() * 2000000000)::int;
begin
  loop n := n + 1; exit when left(encode(extensions.digest('typek1|' || a || '|' || z || '|' || ts || '|' || n, 'sha256'), 'hex'), 4) = '0000'; end loop;
  return jsonb_build_object('ts', ts::text, 'n', n::text);
end $$;
update preverenia set oblast = 'Levoča', platne_do = current_date + 300 where id = 9201;
delete from pripomienky;
do $$ declare t text; begin
  -- kontakt overenému maklérovi
  assert portal_kontakt_makler('22222222-2222-2222-2222-222222222222', 'Klient Novák', '0911 222 333', 'Chcem predať byt', pg_temp.ov2('portal-ozvat', 'ozvat')) = 'ok';
  assert exists (select 1 from web_kontakty where makler_id = '22222222-2222-2222-2222-222222222222' and zdroj = 'callback' and portal and co like 'Chce, aby ste sa mu ozvali%Chcem predať byt'), 'kontakt maklérovi';
  assert exists (select 1 from pripomienky where makler_id = '22222222-2222-2222-2222-222222222222' and poznamka like '%chce, aby ste sa ozvali: Klient Novák%'), 'pripomienka maklérovi';
  begin
    perform portal_kontakt_makler('33333333-3333-3333-3333-333333333333', 'Klient', '0911 222 333', null, pg_temp.ov2('portal-ozvat', 'ozvat'));
    assert false, 'kontakt neoverenému maklérovi prešiel';
  exception when sqlstate '22023' then null; end;
  -- podnet
  assert portal_pv_podnet('m:22222222-2222-2222-2222-222222222222', 'Maklérka neprišla na dohodnutú obhliadku.', 'klient@test.sk', pg_temp.ov2('portal-podnet', 'podnet')) = 'ok';
  assert (select count(*) from preverenia_podnety where preverenie_id = 9201 and kontakt = 'klient@test.sk') = 1, 'podnet sa nezapísal';
  assert exists (select 1 from pripomienky where poznamka like '⚠️ Podnet k pečati – Jana Nováková:%'), 'správca nedostal podnet';
  begin
    perform portal_pv_podnet('m:22222222-2222-2222-2222-222222222222', 'krátke', null, pg_temp.ov2('portal-podnet', 'podnet'));
    assert false, 'krátky podnet prešiel';
  exception when sqlstate '22023' then null; end;
  -- odkaz na pečať: platí len pre aktívnu pečať
  select pecat_token into t from preverenia where id = 9201;
  assert t ~ '^[0-9a-f]{40}$', 'token pečate';
  assert portal_pecat(t)->>'nazov' = 'Jana Nováková' and (portal_pecat(t)->>'zena')::boolean, 'pečať podľa odkazu';
  assert portal_pecat('x') is null and portal_pecat(repeat('a', 40)) is null, 'pečať pre zlý odkaz';
  update preverenia set stav = 'odobrate', dovod = 'test' where id = 9201;
  assert portal_pecat(t) is null, 'odobratá pečať sa dá stiahnuť';
end $$;
-- automatická odpoveď: nová žiadosť z portálu sa zaberie raz, ručne zapísané preverenia nie
do $$ declare j jsonb; begin
  update preverenia set odpoved_odoslana = null where nazov = 'Eva Testová';
  j := _preverenia_odpovede(10);
  assert jsonb_array_length(j->'zoznam') = 1 and j->'zoznam'->0->>'email' = 'eva@test.sk' and j->>'text' like '%{meno}%149 €%', 'odpoveď žiadateľovi: ' || j::text;
  assert jsonb_array_length(_preverenia_odpovede(10)->'zoznam') = 0, 'odpoveď by odišla dvakrát';
  assert not has_function_privilege('anon', '_preverenia_odpovede(int)', 'execute') and not has_function_privilege('authenticated', '_preverenia_odpovede(int)', 'execute'), 'odpovede sú dostupné zvonka';
end $$;
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
do $$ begin
  perform preverenia_odpoved_nastav(false, 'x', 'y');
  assert false, 'maklér zmenil automatickú odpoveď';
exception when raise_exception then null; end $$;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
do $$ begin
  assert (preverenia_odpoved_nastav(false, 'Predmet', 'Nový text odpovede pre žiadateľa.')->>'zapnuta')::boolean = false, 'vypnutie odpovede';
end $$;
reset role;
do $$ begin
  update preverenia set odpoved_odoslana = null where nazov = 'Eva Testová';
  assert jsonb_array_length(_preverenia_odpovede(10)->'zoznam') = 0, 'vypnutá odpoveď sa posiela';
end $$;

-- 190: web cez Týpka – cudzí web sa na karte neodkazuje, ukážka webu z overenia, mesačná platba a pripomienka
update preverenia set stav = 'aktivne', dovod = null, web = 'https://cudzi-web.sk/', oblast = 'Levoča', udaje = udaje || '{"prax_od": 2016}' where id = 9201;
do $$ declare t text := (select pecat_token from preverenia where id = 9201); j jsonb; begin
  assert (select x->>'web' from jsonb_array_elements(portal_makleri()->'makleri') x where x->>'id' = '22222222-2222-2222-2222-222222222222') is null, 'cudzí web z overenia je na karte';
  -- 191: výnimka od hlavného správcu
  update preverenia set udaje = udaje || '{"web_vynimka": true}' where id = 9201;
  assert (select x->>'web' from jsonb_array_elements(portal_makleri()->'makleri') x where x->>'id' = '22222222-2222-2222-2222-222222222222') = 'https://cudzi-web.sk/', 'výnimka pre cudzí web';
  update preverenia set udaje = udaje - 'web_vynimka' where id = 9201;
  j := web_ukazka(t);
  assert j->'web'->>'name' = 'Jana Nováková' and j->'web'->>'area' = 'Levoča' and (j->'web'->>'years')::int = extract(year from current_date)::int - 2016 and (j->>'ukazka')::boolean, 'ukážka webu: ' || coalesce(j::text, 'null');
  assert web_ukazka(repeat('c', 40)) is null and web_ukazka(null) is null, 'ukážka pre zlý kód';
  assert (portal_pecat(t)->>'ukazka')::boolean and portal_pecat(t)->'web' is null, 'pečať bez webu má ponúknuť ukážku';
  insert into weby (makler_id, adresa, koncept, zverejnene, zverejnene_kedy, kancelaria_id) values ('22222222-2222-2222-2222-222222222222', 'jana-db', '{}', '{"name":"Jana"}', now(), 1);
  assert (portal_pecat(t)->>'web')::boolean and portal_pecat(t)->'ukazka' is null, 'pečať s webom z Týpka';
  -- mesačná platba: pripomienka týždeň vopred, po ďalšej platbe znova
  delete from preverenia_platby where preverenie_id = 9201; delete from pripomienky;
  insert into preverenia_platby (preverenie_id, suma, obdobie_od, obdobie_do) values (9201, 3.29, current_date - 10, current_date + 20);
  assert _preverenia_koniec() = 0, 'mesačná platba: pripomienka 20 dní vopred';
  update preverenia set platne_do = current_date + 6 where id = 9201;
  assert _preverenia_koniec() = 1 and _preverenia_koniec() = 0, 'mesačná platba: pripomienka týždeň vopred raz';
  update preverenia set platne_do = current_date + 5 + 30 where id = 9201;
  perform _preverenia_koniec();
  update preverenia set platne_do = current_date + 4 where id = 9201;
  assert _preverenia_koniec() = 1, 'mesačná platba: pripomienka aj ďalší mesiac';
end $$;
