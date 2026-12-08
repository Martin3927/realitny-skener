-- Odložiť pripomienku (migrácia 194): vlastnú áno, cudziu nie (len admin), do minulosti nie.
\set ON_ERROR_STOP on
insert into pripomienky (makler_id, cas, poznamka, druh, kancelaria_id, push_odoslany, hotovo)
values ('22222222-2222-2222-2222-222222222222', now() - interval '1 hour', 'Test odložiť', 'volat', 1, now(), null);
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
select odlozit_pripomienku((select id from pripomienky where poznamka = 'Test odložiť'), now() + interval '1 hour');
do $$ begin
  perform odlozit_pripomienku((select id from pripomienky where poznamka = 'Test odložiť'), now() - interval '1 day');
  assert false, 'odložiť do minulosti prešlo';
exception when raise_exception then null; end $$;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
do $$ begin
  perform odlozit_pripomienku((select id from pripomienky where poznamka = 'Test odložiť'), now() + interval '2 hours');
  assert false, 'kolega odložil cudziu pripomienku';
exception when raise_exception then null; end $$;
reset role;
do $$ declare r pripomienky%rowtype; begin
  select * into r from pripomienky where poznamka = 'Test odložiť';
  assert r.cas > now() + interval '55 minutes' and r.cas < now() + interval '65 minutes', 'čas sa neposunul';
  assert r.push_odoslany is null, 'upozornenie do mobilu by znova neprišlo';
  assert r.druh = 'volat' and r.poznamka = 'Test odložiť', 'zmenilo sa niečo iné ako čas';
end $$;
