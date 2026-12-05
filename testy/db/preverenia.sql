-- Preverené kancelárie a makléri (migrácia 178). Spúšťa testy/spusti_testy.sh.
\set ON_ERROR_STOP on

-- hlavný správca = Martin (11111111…), bežný maklér = Jana (22222222…)
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);

-- 1) kancelária, maklér pod ňou a samostatný maklér
insert into preverenia (id, druh, nazov, kancelaria_id, stav) overriding system value values (9001, 'kancelaria', 'Alpha Reality', 1, 'ziadost');
insert into preverenia (id, druh, nazov, nadradena_id, makler_id, stav) overriding system value
  values (9002, 'makler', 'Jana Nováková', 9001, '22222222-2222-2222-2222-222222222222', 'ziadost');
insert into preverenia (id, druh, nazov, kancelaria_text, stav) overriding system value values (9003, 'makler', 'Samo Samostatný', 'Iná realitka', 'ziadost');
do $$ begin
  assert (select count(*) from preverenia) = 3, 'hlavný správca nevidí preverenia';
  assert (select jsonb_array_length(historia) from preverenia where id = 9001) = 1, 'história nezapísala žiadosť';
  assert (select historia->0->>'stav' from preverenia where id = 9001) = 'ziadost', 'v histórii chýba stav';
end $$;

-- maklér nemôže byť pod maklérom, kancelária nemôže mať makléra ani nadradenú
do $$ begin
  insert into preverenia (druh, nazov, nadradena_id) values ('makler', 'Zlý', 9003);
  assert false, 'maklér pod maklérom prešiel';
exception when raise_exception then null; end $$;
do $$ begin
  insert into preverenia (druh, nazov, makler_id) values ('kancelaria', 'Zlá', '33333333-3333-3333-3333-333333333333');
  assert false, 'kancelária s maklérom prešla';
exception when check_violation then null; end $$;
do $$ begin
  update preverenia set druh = 'kancelaria' where id = 9003;
  assert false, 'zmena druhu prešla';
exception when raise_exception or check_violation then null; end $$;
-- ten istý maklér z Týpka dvakrát nie
do $$ begin
  insert into preverenia (druh, nazov, makler_id) values ('makler', 'Jana znova', '22222222-2222-2222-2222-222222222222');
  assert false, 'dvojité preverenie toho istého makléra prešlo';
exception when unique_violation then null; end $$;

-- 2) platí sa až po schválení
do $$ begin
  insert into preverenia_platby (preverenie_id, suma, obdobie_od, obdobie_do) values (9002, 79, current_date, current_date + 364);
  assert false, 'platba pred schválením prešla';
exception when raise_exception then null; end $$;
do $$ begin
  update preverenia set stav = 'aktivne' where id = 9002;
  assert false, 'odznak sa zapol bez platby';
exception when raise_exception then null; end $$;

update preverenia set stav = 'preverovanie' where id = 9002;
update preverenia set stav = 'doplnit', dovod = 'chýba poistenie' where id = 9002;
update preverenia set stav = 'preverovanie' where id = 9002;
update preverenia set stav = 'schvalene' where id = 9002;
do $$ begin
  assert (select schvalene is not null from preverenia where id = 9002), 'chýba čas schválenia';
  assert (select historia->2->>'dovod' from preverenia where id = 9002) = 'chýba poistenie', 'v histórii chýba dôvod doplnenia';
end $$;

insert into preverenia_platby (id, preverenie_id, suma, obdobie_od, obdobie_do) overriding system value values (9501, 9002, 79, current_date, current_date + 364);
do $$ begin
  assert (select stav from preverenia where id = 9002) = 'aktivne', 'platba nezapla odznak';
  assert (select platne_do from preverenia where id = 9002) = current_date + 364, 'platba neposunula platnosť';
end $$;
-- obnova na ďalší rok posunie platnosť ďalej, začiatok ostane
insert into preverenia_platby (id, preverenie_id, suma, obdobie_od, obdobie_do) overriding system value values (9502, 9002, 79, current_date + 365, current_date + 729);
do $$ begin
  assert (select platne_od from preverenia where id = 9002) = current_date, 'obnova zmenila začiatok platnosti';
  assert (select platne_do from preverenia where id = 9002) = current_date + 729, 'obnova neposunula platnosť';
end $$;
delete from preverenia_platby where id = 9502;
do $$ begin
  assert (select platne_do from preverenia where id = 9002) = current_date + 364, 'zmazaná obnova nevrátila platnosť';
end $$;

-- 3) portál: odznaky predvolene vypnuté; po zapnutí len platné, prepojené a aktívne
reset role;
set role anon;
do $$ begin
  assert portal_preverenia() = '{"makleri": {}, "kancelarie": {}}'::jsonb, 'odznaky na portáli nie sú predvolene vypnuté';
end $$;
reset role;
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
select preverenia_portal_nastav(true);
do $$ begin assert preverenia_portal(), 'zapnutie odznakov sa neuložilo'; end $$;
reset role;
set role anon;
do $$ begin
  assert portal_preverenia()->'makleri' ? '22222222-2222-2222-2222-222222222222', 'zaplatený maklér nemá odznak';
  assert not (portal_preverenia()->'kancelarie' ? 'alpha'), 'neschválená kancelária má odznak';
end $$;
reset role;
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
update preverenia set stav = 'odobrate', dovod = 'sťažnosti' where id = 9002;
reset role;
set role anon;
do $$ begin
  assert not (portal_preverenia()->'makleri' ? '22222222-2222-2222-2222-222222222222'), 'odobratý odznak je stále na portáli';
end $$;
reset role;
-- po platnosti zmizne
update preverenia set stav = 'aktivne' where id = 9002;
update preverenia set platne_do = current_date - 1, platne_od = current_date - 366 where id = 9002;
set role anon;
do $$ begin
  assert not (portal_preverenia()->'makleri' ? '22222222-2222-2222-2222-222222222222'), 'odznak po platnosti je na portáli';
end $$;
reset role;

-- 4) bežný maklér ani anonym nevidia nič a nič nezmenia
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
do $$ begin
  assert (select count(*) from preverenia) = 0, 'maklér vidí preverenia';
  assert (select count(*) from preverenia_platby) = 0, 'maklér vidí platby preverení';
end $$;
do $$ begin
  perform preverenia_portal_nastav(false);
  assert false, 'maklér prepol odznaky na portáli';
exception when raise_exception then null; end $$;
do $$ begin
  perform preverenia_typek();
  assert false, 'maklér dostal zoznam kancelárií a maklérov';
exception when raise_exception then null; end $$;
do $$ begin
  insert into preverenia (druh, nazov) values ('kancelaria', 'Cudzia');
  assert false, 'maklér zapísal preverenie';
exception when insufficient_privilege then null; end $$;
reset role;
set role anon;
do $$ begin
  perform 1 from preverenia;
  assert false, 'anonym číta preverenia';
exception when insufficient_privilege then null; end $$;
reset role;

-- 5) údaje z Týpka a zmazanie kancelárie s maklérmi
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
do $$ begin
  assert (preverenie_v_typku(9002)->>'aktivny')::boolean, 'údaje z Týpka o maklérovi chýbajú';
  assert (preverenie_v_typku(9001)->>'makleri')::int = 3, 'údaje z Týpka o kancelárii nesedia';
  assert preverenie_v_typku(9003) is null, 'neprepojený maklér má údaje z Týpka';
  assert jsonb_array_length(preverenia_typek()->'kancelarie') = 1, 'v zozname kancelárií je aj skrytá kancelária kontaktov';
end $$;
do $$ begin
  delete from preverenia where id = 9001;
  assert false, 'kancelária s maklérmi sa zmazala';
exception when raise_exception then null; end $$;
delete from preverenia where id = 9002;
delete from preverenia where id = 9001;
do $$ begin
  assert (select count(*) from preverenia) = 1, 'zmazanie nefunguje';
  assert (select count(*) from preverenia_platby) = 0, 'platby zmazaného preverenia ostali';
end $$;
reset role;
