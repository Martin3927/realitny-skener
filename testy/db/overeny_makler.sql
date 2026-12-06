-- Overený maklér – obsah rozbaľovacieho odznaku na portáli (migrácia 179). Spúšťa testy/spusti_testy.sh.
\set ON_ERROR_STOP on

insert into preverenia (id, druh, nazov, makler_id, stav, udaje, kontroly) overriding system value values
 (9101, 'makler', 'Jana Nováková', '22222222-2222-2222-2222-222222222222', 'schvalene',
  jsonb_build_object('rsc', true, 'prax_od', extract(year from current_date)::int - 11, 'obchody_12m', 8, 'google_hodnotenie', 4.9, 'google_pocet', 120,
                     'narks', true, 'fb_hodnotenie', 4.7, 'fb_pocet', 3, 'odporucanie', '  Jana je najlepšia na byty v Spišskej.  ',
                     'sluzby', jsonb_build_array('Výkup nehnuteľností', '3D virtuálne prehliadky'), 'sluzby_ine', E'Fotenie a točenie dronom\nVideo prehliadka, Výkup nehnuteľností',
                     'bez_kancelarie', true, 'adresa_kancelarie', 'Nepoužije sa 5', 'opravnenie_druh', 'zivnost'),
  '{"totoznost":{"s":"ok"},"opravnenie":{"s":"ok"},"skolenia":{"s":"ok"},"prax":{"s":"ok"},"obchody":{"s":"nie"},"recenzie":{"s":"ok"},"clenstvo":{"s":"ok"},
    "zalohy":{"s":"ok"},"goaml":{"s":"ok"},"aml_skolenie":{"s":"ok"},"poistenie":{"s":"na"},"facebook":{"s":"ok"}}'::jsonb);
insert into preverenia_platby (preverenie_id, suma, obdobie_od, obdobie_do) values (9101, 0, current_date, current_date + 364);
insert into preverenia (id, druh, nazov, kancelaria_id, adresa, stav, udaje, kontroly) overriding system value values
 (9102, 'kancelaria', 'Alpha Reality', 1, 'Letná 1, Spišská Nová Ves', 'schvalene', jsonb_build_object('prax_od', extract(year from current_date)::int - 1, 'rsc', true),
  '{"prax":{"s":"ok"},"skolenia":{"s":"ok"},"dopyt":{"s":"ok"}}'::jsonb);
insert into preverenia_platby (preverenie_id, suma, obdobie_od, obdobie_do) values (9102, 149, current_date, current_date + 364);
-- maklér pod kanceláriou bez vlastnej adresy dostane adresu kancelárie
insert into preverenia (id, druh, nazov, nadradena_id, makler_id, stav) overriding system value values (9103, 'makler', 'Peter Kováč', 9102, '33333333-3333-3333-3333-333333333333', 'schvalene');
insert into preverenia_platby (preverenie_id, suma, obdobie_od, obdobie_do) values (9103, 49, current_date, current_date + 364);
insert into nastavenia (kluc, hodnota) values ('preverenia_portal', 'true') on conflict (kluc) do update set hodnota = 'true';

set role anon;
do $$
declare j jsonb := portal_preverenia()->'makleri'->'22222222-2222-2222-2222-222222222222';
        k jsonb := portal_preverenia()->'kancelarie'->'alpha';
        t text;
begin
  assert j is not null, 'Jana nemá odznak na portáli';
  t := (select string_agg(x->>'t', ' | ') from jsonb_array_elements(j->'vyhody') x);
  assert t like 'Oprávnenie na realitnú činnosť | Titul RSc.%', 'oprávnenie a RSc. nie sú prvé výhody: ' || t;
  assert (j->'vyhody'->0->>'d') = 'má oprávnenie na viazanú živnosť: Sprostredkovanie predaja, prenájmu a kúpy nehnuteľností (realitná činnosť)', 'zlý popis oprávnenia';
  assert t like '%11 rokov v realitách%', 'chýba prax: ' || t;
  assert t not like '%obchod%', 'neoverené obchody sú na portáli: ' || t;
  assert t like '%Hodnotenie 4,9 na Googli%', 'chýba Google: ' || t;
  assert exists (select 1 from jsonb_array_elements(j->'vyhody') x where x->>'t' like '%Googli' and x->>'d' = '120 recenzií'), 'zlý počet recenzií';
  assert exists (select 1 from jsonb_array_elements(j->'vyhody') x where x->>'t' like '%Facebooku' and x->>'d' = '3 recenzie'), 'zlé skloňovanie recenzií na Facebooku';
  assert t like '%Člen NARKS%' and t not like '%Realitnej únie%', 'zlé členstvo: ' || t;
  assert t like '%Zálohy v bezpečí%', 'chýbajú zálohy';
  assert t not like '%Poistenie%', 'poistenie „netýka sa“ je na portáli';
  assert exists (select 1 from jsonb_array_elements(j->'vyhody') x where x->>'t' like 'Plní povinnosti%' and x->>'d' = 'registrácia v goAML a školenie AML'), 'zlý AML';
  assert j->>'text' = 'Jana je najlepšia na byty v Spišskej.', 'vlastný text odporúčania: ' || coalesce(j->>'text', 'null');
  assert j->'overene' ? 'osobný videohovor' and not (j->'overene' ? 'totožnosť') and not (j->'overene' ? 'uzavreté obchody') and not (j->'overene' ? 'poistenie'), 'zlý zoznam overených bodov';
  assert (j->>'do')::date = current_date + 364, 'zlá platnosť';
  -- kancelária: 1 rok na trhu, bez RSc. (to je len pre makléra), predvolený text
  t := (select string_agg(x->>'t', ' | ') from jsonb_array_elements(k->'vyhody') x);
  assert t = '1 rok na trhu | Rýchla odpoveď', 'výhody kancelárie: ' || coalesce(t, 'null');
  assert not exists (select 1 from jsonb_array_elements(k->'vyhody') x where x->>'t' like 'Oprávnenie%'), 'neoverené oprávnenie kancelárie je na portáli';
  assert k->>'text' is null, 'kancelária má text bez zadania';
  -- služby a kancelária
  assert j->'sluzby' = '["Výkup nehnuteľností", "3D virtuálne prehliadky", "Fotenie a točenie dronom", "Video prehliadka"]'::jsonb, 'služby makléra: ' || (j->'sluzby')::text;
  assert j->'kancelaria' = '{"bez": true}'::jsonb, 'bez kamennej kancelárie: ' || coalesce((j->'kancelaria')::text, 'null');
  assert k->'kancelaria'->>'adresa' = 'Letná 1, Spišská Nová Ves', 'adresa kancelárie';
  assert k->'sluzby' = '[]'::jsonb, 'kancelária bez služieb má prázdny zoznam';
  assert portal_preverenia()->'makleri'->'33333333-3333-3333-3333-333333333333'->'kancelaria'->>'adresa' = 'Letná 1, Spišská Nová Ves', 'maklér nezdedil adresu kancelárie';
end $$;
do $$ begin
  perform _preverenie_verejne(p) from preverenia p;
  assert false, 'anonym volá _preverenie_verejne';
exception when insufficient_privilege then null; end $$;
-- 183: overený maklér je medzi maklérmi portálu aj bez ponúk a bez webu, neoverený nie
do $$ declare z jsonb := portal_makleri(); begin
  assert exists (select 1 from jsonb_array_elements(z->'makleri') x where x->>'id' = '22222222-2222-2222-2222-222222222222' and (x->>'ponuk')::int = 0),
    'overená Jana bez ponúk nie je medzi maklérmi portálu: ' || (z->'makleri')::text;
  assert exists (select 1 from jsonb_array_elements(z->'makleri') x where x->>'id' = '33333333-3333-3333-3333-333333333333'), 'overený Peter pod kanceláriou chýba';
  assert not exists (select 1 from jsonb_array_elements(z->'makleri') x where x->>'id' = '11111111-1111-1111-1111-111111111111'), 'neoverený maklér bez ponúk je na portáli';
  assert z->'kancelarie' ? 'alpha', 'chýba kancelária overeného makléra';
end $$;
reset role;

-- náhľad v Správe zákazníkov: hlavný správca áno, maklér nie
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
do $$ begin
  assert jsonb_array_length(preverenie_nahlad(9101)->'vyhody') = 8, 'náhľad nemá 8 výhod: ' || (preverenie_nahlad(9101)->'vyhody')::text;
end $$;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
do $$ begin
  perform preverenie_nahlad(9101);
  assert false, 'maklér videl náhľad preverenia';
exception when raise_exception then null; end $$;
reset role;

-- 184: fotka a údaje z overenia na karte overeného makléra (ak ich nemá z profilu ani z webu)
update makleri set telefon = null, foto = null where id = '22222222-2222-2222-2222-222222222222';
update preverenia set foto = 'https://x.supabase.co/storage/v1/object/public/preverenia/9101/jana.webp',
  oblast = '  Spišská Nová Ves,   Levoča ', telefon = '0900 111 222', web = 'https://jana.sk/' where id = 9101;
update preverenia set foto = 'https://x.supabase.co/storage/v1/object/public/preverenia/9102/logo.png' where id = 9102;
set role anon;
do $$ declare j jsonb := (select x from jsonb_array_elements(portal_makleri()->'makleri') x where x->>'id' = '22222222-2222-2222-2222-222222222222');
begin
  assert j->>'foto' = 'https://x.supabase.co/storage/v1/object/public/preverenia/9101/jana.webp', 'fotka z overenia: ' || coalesce(j->>'foto', 'null');
  assert j->>'oblast' = 'Spišská Nová Ves, Levoča', 'oblasť z overenia: ' || coalesce(j->>'oblast', 'null');
  assert (j->>'roky')::int = 11, 'roky praxe z overenia: ' || coalesce(j->>'roky', 'null');
  assert j->>'telefon' = '0900 111 222', 'telefón z overenia: ' || coalesce(j->>'telefon', 'null');
  assert j->>'web' is null, 'cudzí web z overenia sa nemá odkazovať (od 190 len web z Týpka): ' || coalesce(j->>'web', 'null');
  assert portal_makleri()->'kancelarie'->'alpha'->>'logo' = 'https://x.supabase.co/storage/v1/object/public/preverenia/9102/logo.png', 'logo kancelárie z overenia';
end $$;
reset role;
-- neoverený bod Prax → roky z overenia sa neukážu; zlý odkaz na fotku sa neuloží
update preverenia set kontroly = jsonb_set(kontroly, '{prax}', '{"s":"nie"}') where id = 9101;
do $$ begin
  assert (select x->>'roky' from jsonb_array_elements(portal_makleri()->'makleri') x where x->>'id' = '22222222-2222-2222-2222-222222222222') is null, 'neoverená prax je na karte';
end $$;
do $$ begin
  update preverenia set foto = 'javascript:alert(1)' where id = 9101;
  assert false, 'uložil sa zlý odkaz na fotku';
exception when check_violation then null; end $$;

-- 185: titul RSc. – popis v pečati a pri mene overeného makléra; „RSc“ bez bodky sa opraví
update makleri set titul_pred = null, titul_za = null where id = '22222222-2222-2222-2222-222222222222';
update makleri set titul_pred = 'Mgr.', titul_za = 'PhD., rsc' where id = '33333333-3333-3333-3333-333333333333';
set role anon;
do $$ declare z jsonb := portal_makleri()->'makleri'; begin
  assert (select x->>'meno' from jsonb_array_elements(z) x where x->>'id' = '22222222-2222-2222-2222-222222222222') = 'Jana Nováková, RSc.',
    'overené RSc. pri mene: ' || coalesce((select x->>'meno' from jsonb_array_elements(z) x where x->>'id' = '22222222-2222-2222-2222-222222222222'), 'null');
  assert (select x->>'meno' from jsonb_array_elements(z) x where x->>'id' = '33333333-3333-3333-3333-333333333333') = 'Mgr. Peter Kováč, PhD., RSc.',
    'RSc. z profilu s bodkou na konci: ' || coalesce((select x->>'meno' from jsonb_array_elements(z) x where x->>'id' = '33333333-3333-3333-3333-333333333333'), 'null');
  assert exists (select 1 from jsonb_array_elements(portal_preverenia()->'makleri'->'22222222-2222-2222-2222-222222222222'->'vyhody') v
                 where v->>'t' = 'Titul RSc.' and v->>'d' = 'najvyšší kariérny titul v realitách na Slovensku'), 'popis RSc. v pečati';
end $$;
reset role;

-- 186: maklér overenej kancelárie preberá jej plusové body; maklérka podľa priezviska alebo voľby
update preverenia set udaje = udaje || '{"google_hodnotenie":4.8,"google_pocet":175}',
  kontroly = kontroly || '{"recenzie":{"s":"ok"},"zalohy":{"s":"ok"},"goaml":{"s":"ok"}}' where id = 9102;
update preverenia set kontroly = '{"goaml":{"s":"nie"}}' where id = 9103;
set role anon;
do $$ declare j jsonb := portal_preverenia()->'makleri'->'33333333-3333-3333-3333-333333333333';
              t text := (select string_agg((x->>'t') || ' – ' || (x->>'d'), ' | ') from jsonb_array_elements(j->'vyhody') x);
begin
  assert t like '%Hodnotenie 4,8 na Googli – 175 recenzií kancelárie Alpha Reality%', 'zdedené recenzie: ' || coalesce(t, 'null');
  assert t like '%Zálohy v bezpečí%', 'zdedené zálohy: ' || coalesce(t, 'null');
  assert t not like '%praniu%', 'nesplnený goAML makléra sa nemá prevziať: ' || t;
  assert j->'zena' is null, 'Peter je označený ako maklérka';
  assert (portal_preverenia()->'makleri'->'22222222-2222-2222-2222-222222222222'->>'zena')::boolean, 'Jana Nováková nie je maklérka';
end $$;
reset role;
update preverenia set udaje = udaje || '{"pohlavie":"m"}' where id = 9101;
do $$ begin assert _preverenie_verejne(p)->'zena' is null from preverenia p where id = 9101; end $$;
update preverenia set udaje = udaje - 'pohlavie' where id = 9101;

-- po vypnutí odznakov nič
update nastavenia set hodnota = 'false' where kluc = 'preverenia_portal';
do $$ begin assert portal_preverenia() = '{"makleri": {}, "kancelarie": {}}'::jsonb, 'vypnuté odznaky sú na portáli'; end $$;
-- 183: po vypnutí odznakov overený maklér bez ponúk a bez webu z portálu zmizne
set role anon;
do $$ begin
  assert not exists (select 1 from jsonb_array_elements(portal_makleri()->'makleri') x where x->>'id' = '22222222-2222-2222-2222-222222222222'), 'maklér bez ponúk je na portáli pri vypnutých odznakoch';
end $$;
reset role;
-- 183: po skončení platnosti tiež nie
update nastavenia set hodnota = 'true' where kluc = 'preverenia_portal';
update preverenia set platne_od = current_date - 366, platne_do = current_date - 1 where id = 9101;
do $$ begin
  assert not exists (select 1 from jsonb_array_elements(portal_makleri()->'makleri') x where x->>'id' = '22222222-2222-2222-2222-222222222222'), 'maklér s prepadnutou pečaťou bez ponúk je na portáli';
end $$;
