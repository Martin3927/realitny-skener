-- Overenie: žiadosť z portálu, pripomienka pred koncom platnosti, počítadlo, pečať na webe (migrácia 187).
\set ON_ERROR_STOP on
insert into nastavenia (kluc, hodnota) values ('preverenia_portal', 'true') on conflict (kluc) do update set hodnota = 'true';

-- A) žiadosť z portálu (overenie formulára = výpočet ako v prehliadači)
create function pg_temp.ov() returns jsonb language plpgsql as $$
declare ts bigint := extract(epoch from now())::bigint; n int := (random() * 1000000)::int;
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
