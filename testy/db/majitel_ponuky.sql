-- Databázový test: majiteľ v ponuke – meno a priezvisko, spoluvlastníci, GDPR; práva
\set ON_ERROR_STOP on
insert into nehnutelnosti (makler_id, nazov, stav, transakcia, kategoria, typ, cena, obec, okres, historia_cien) values
  ('22222222-2222-2222-2222-222222222222', 'Byt s majiteľom', 'aktivne', 'predaj', 'byty', '2-izbový byt', 99000, 'Levoča', 'Levoča', '[]');
select set_config('typek.n', (select id::text from nehnutelnosti where nazov = 'Byt s majiteľom'), false);
create function pg_temp.pokus_prejde(p_sql text) returns boolean language plpgsql as $$
begin execute p_sql; return true; exception when others then return false; end $$;
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
select ulozit_majitela(current_setting('typek.n')::bigint, '{"majitel_krstne":" Ján ","majitel_priezvisko":"Novák","gdpr_suhlas":true,
  "spoluvlastnici":[{"meno":"Eva Nováková","telefon":"0905 111 222","podiel":"1/2"},{"meno":"","telefon":""},{"meno":"Peter Novák","email":"p@x.sk","nezmysel":1}]}');
do $$ declare i nehnutelnosti_interne;
begin
  select * into i from nehnutelnosti_interne where nehnutelnost_id = current_setting('typek.n')::bigint;
  assert i.majitel_krstne = 'Ján' and i.majitel_priezvisko = 'Novák' and i.majitel_meno = 'Ján Novák', 'meno zložené: ' || coalesce(i.majitel_meno, '-');
  assert jsonb_array_length(i.spoluvlastnici) = 2 and i.spoluvlastnici->0->>'podiel' = '1/2' and not (i.spoluvlastnici->1 ? 'nezmysel'), 'spoluvlastníci očistení: ' || i.spoluvlastnici::text;
  assert i.gdpr_suhlas and i.gdpr_datum = current_date, 'GDPR s dnešným dátumom';
end $$;
-- iný maklér nezmení
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
do $$ begin assert not pg_temp.pokus_prejde(format('select ulozit_majitela(%s, %L)', current_setting('typek.n'), '{"majitel_krstne":"X"}')), 'cudzí maklér nemení'; end $$;
-- administrátor zruší GDPR → bez dátumu; prázdne meno nechá pôvodné celé meno
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
select ulozit_majitela(current_setting('typek.n')::bigint, '{"gdpr_suhlas":false}');
reset role;
do $$ declare i nehnutelnosti_interne;
begin
  select * into i from nehnutelnosti_interne where nehnutelnost_id = current_setting('typek.n')::bigint;
  assert not i.gdpr_suhlas and i.gdpr_datum is null, 'GDPR zrušené';
  assert i.majitel_meno = 'Ján Novák' and i.majitel_krstne is null, 'bez mena a priezviska ostane pôvodné celé meno';
end $$;
