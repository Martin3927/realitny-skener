-- Databázový test: konanie o vklade – číslo konania, pracovisko, stav; povolený vklad odklikne rozhodnutie katastra; prerušené zastaví lehotu.
\set ON_ERROR_STOP on
\set JANA '22222222-2222-2222-2222-222222222222'
update makleri set pristup = array_append(coalesce(pristup, '{}'), 'obchody') where id = :'JANA' and not ('obchody' = any(coalesce(pristup, '{}')));
insert into obchody (kancelaria_id, makler_id, nazov, stav, transakcia, kroky)
values (1, :'JANA', 'Obchod Kataster', 'zmluvy', 'predaj', '{"podpis_kz":"2026-11-10","kupna_cena":"2026-11-12"}');
select id as obch from obchody where nazov = 'Obchod Kataster' \gset
select set_config('typek.obch', :'obch', false);

do $$ begin
  assert _cislo_konania('v-1234/26') = 'V 1234/2026', 'v-1234/26';
  assert _cislo_konania(' V 0055 / 2026 ') = 'V 55/2026', 'nuly a medzery';
  assert _cislo_konania('Z12/2025') = 'Z 12/2025', 'záznam';
  assert _cislo_konania('1234/2026') is null and _cislo_konania('V 12') is null, 'neplatné';
end $$;

begin;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', true);
do $$ declare r jsonb; v_id bigint := current_setting('typek.obch')::bigint;
begin
  -- pred podaním návrhu sa konanie nezapíše
  begin perform obchod_konanie(v_id, '{"cislo":"V 1234/2026"}'); assert false, 'bez návrhu na vklad'; exception when raise_exception then null; end;
  r := obchod_krok(v_id, 'vklad', true);
  assert _obchod_lehota((select o from obchody o where o.id = v_id)) is not null, 'lehota beží';
  begin perform obchod_konanie(v_id, '{"cislo":"1234"}'); assert false, 'zlé číslo'; exception when raise_exception then null; end;
  begin perform obchod_konanie(v_id, '{"stav":"iny"}'); assert false, 'zlý stav'; exception when raise_exception then null; end;
  r := obchod_konanie(v_id, '{"cislo":"v-1234/26","pracovisko":" Levoča "}');
  assert r ->> 'vklad_cislo' = 'V 1234/2026' and r ->> 'vklad_pracovisko' = 'Levoča', 'číslo a pracovisko';
  r := obchod_konanie(v_id, '{"stav":"prerusene"}');
  assert r ->> 'vklad_stav' = 'prerusene' and (r ->> 'vklad_stav_kedy')::date = current_date, 'prerušené';
  assert _obchod_lehota((select o from obchody o where o.id = v_id)) is null, 'pri prerušenom lehota stojí';
  r := obchod_konanie(v_id, '{"stav":"konanie"}');
  assert _obchod_lehota((select o from obchody o where o.id = v_id)) is not null, 'po obnovení lehota zas beží';
  r := obchod_konanie(v_id, '{"stav":"povolene"}');
  assert r -> 'kroky' ? 'kataster' and r ->> 'stav' = 'kataster', 'povolený vklad odklikol rozhodnutie katastra: ' || (r ->> 'stav');
  assert r ->> 'vklad_cislo' = 'V 1234/2026', 'číslo ostalo';
  -- opakované „povolené“ nič nepokazí
  r := obchod_konanie(v_id, '{"stav":"povolene"}');
  assert r -> 'kroky' ? 'kataster', 'stále odkliknuté';
end $$;
commit;

-- iný maklér nič nezmení
begin;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', true);
do $$ begin
  begin perform obchod_konanie(current_setting('typek.obch')::bigint, '{"stav":"zamietnute"}'); assert false, 'Peter zmenil konanie';
  exception when raise_exception or insufficient_privilege then null; end;
end $$;
commit;
select 'konanie o vklade: OK';
