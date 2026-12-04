-- Uvoľnenie vymaže Nedvíha (migrácia 174). Spúšťa testy/spusti_testy.sh.
\set ON_ERROR_STOP on

-- 1) Jana: Nedvíha → SMS → Uvoľniť → karta je čistá, pripomienka „Znova zavolať“ zrušená, história ostáva
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
select prevziat('bazos:c3');
select zapisat_hovor('bazos:c3', 'Nedvíha', 'skúsim poobede');
select oznacit_kontakt('bazos:c3', 'sms', true);
select uvolnit('bazos:c3');
reset role;
do $$ begin
  assert (select makler_id is null and posledny_vysledok is null and posledna_poznamka is null and posledny_hovor is null
                 and pocet_hovorov = 0 and sms is null and sms_kto is null and email is null
          from prevzatia where inzerat_id = 'bazos:c3'), 'po uvoľnení ostal stav Nedvíha na karte';
  assert not exists (select 1 from pripomienky where inzerat_id = 'bazos:c3' and druh = 'volat' and zrusena is null and hotovo is null),
    'pripomienka Znova zavolať ostala aktívna';
  assert (select count(*) from aktivity where inzerat_id = 'bazos:c3' and typ = 'hovor') = 1, 'história hovoru sa nemá mazať';
  assert exists (select 1 from aktivity where inzerat_id = 'bazos:c3' and typ = 'uvolnenie' and poznamka like '%Nedvíha vymazané%'),
    'v histórii chýba, že sa Nedvíha vymazalo';
end $$;

-- 2) Peter prevezme po Jane: SMS bez vlastného hovoru nejde, po hovore áno; pokusy začínajú od 1
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
select prevziat('bazos:c3');
do $$ begin
  perform oznacit_kontakt('bazos:c3', 'sms', true);
  assert false, 'SMS prešla bez hovoru nového makléra (starý pokus bol vymazaný)';
exception when raise_exception then null;
end $$;
select zapisat_hovor('bazos:c3', 'Nedvíha', '');
select oznacit_kontakt('bazos:c3', 'sms', true);
reset role;
do $$ begin
  assert (select pocet_hovorov = 1 and sms is not null from prevzatia where inzerat_id = 'bazos:c3'), 'po vlastnom hovore SMS nešla';
  assert _pokusy_nedviha('bazos:c3', now(), 1) = 1, 'pokusy Nedvíha sa po vymazaní nezačali od 1';
  assert exists (select 1 from pripomienky where inzerat_id = 'bazos:c3' and druh = 'volat' and zrusena is null and poznamka like '%1. pokus%'),
    'pripomienka nového makléra nemá 1. pokus';
end $$;

-- 3) Iný výsledok ako Nedvíha sa pri uvoľnení nemaže (kolegovia majú vedieť, že predáva cez inú RK)
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
select prevziat('bazos:c1');
select zapisat_hovor('bazos:c1', 'Predáva cez inú RK', 'má zmluvu s RK');
select uvolnit('bazos:c1');
reset role;
do $$ begin
  assert (select posledny_vysledok = 'Predáva cez inú RK' and pocet_hovorov = 1 from prevzatia where inzerat_id = 'bazos:c1'),
    'výsledok Predáva cez inú RK sa nemal vymazať';
  assert not exists (select 1 from aktivity where inzerat_id = 'bazos:c1' and typ = 'uvolnenie' and poznamka like '%Nedvíha%'),
    'pri inom výsledku sa nemá písať Nedvíha vymazané';
end $$;

-- 4) Administrátor: Presunúť na → voľný vymaže Nedvíha; presun na iného makléra nie
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
select prevziat('bazos:c2');
select zapisat_hovor('bazos:c2', 'Nedvíha', '');
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
select presunut('bazos:c2', '33333333-3333-3333-3333-333333333333');
reset role;
do $$ begin
  assert (select posledny_vysledok = 'Nedvíha' and makler_id = '33333333-3333-3333-3333-333333333333' from prevzatia where inzerat_id = 'bazos:c2'),
    'presun na iného makléra nemá mazať Nedvíha';
end $$;
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
select presunut('bazos:c2', null);
reset role;
do $$ begin
  assert (select makler_id is null and posledny_vysledok is null and pocet_hovorov = 0 from prevzatia where inzerat_id = 'bazos:c2'),
    'presun na voľný nevymazal Nedvíha';
  assert exists (select 1 from aktivity where inzerat_id = 'bazos:c2' and typ = 'presun' and poznamka like '%voľný · Nedvíha vymazané%'),
    'v histórii presunu chýba Nedvíha vymazané';
end $$;

-- 5) Automatické uvoľnenie po 24 h sa nemení – Nedvíha ostáva
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
select prevziat('bazos:d1');
select zapisat_hovor('bazos:d1', 'Nedvíha', '');
reset role;
update prevzatia set upravene = now() - interval '25 hours' where inzerat_id = 'bazos:d1';
select auto_uvolnit();
do $$ begin
  assert (select makler_id is null and posledny_vysledok = 'Nedvíha' from prevzatia where inzerat_id = 'bazos:d1'),
    'automatické uvoľnenie sa malo správať ako doteraz';
end $$;

select 'Uvoľnenie vymaže Nedvíha – v poriadku';
