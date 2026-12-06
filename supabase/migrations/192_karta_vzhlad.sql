-- Karta nehnuteľnosti: vzhľad a animácie (veľká titulná fotka, video na titulke, animácie, mozaika, ikony, rohy, karty, lišta s cenou).
-- Uloženie karty doteraz neznáme kľúče zahadzovalo – pribúda časť „vzhlad“. Kto ju neuloží, má kartu ako doteraz.
CREATE OR REPLACE FUNCTION public.ulozit_kartu_ponuky(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_bloky jsonb; v_m jsonb := case when jsonb_typeof(p->'moznosti') = 'object' then p->'moznosti' else '{}'::jsonb end;
  v_z jsonb := case when jsonb_typeof(p->'vzhlad') = 'object' then p->'vzhlad' else '{}'::jsonb end;
  v_urok numeric; v jsonb;
  POVOLENE constant text[] := array['galeria', 'zaklad', 'media', 'popis', 'parametre', 'vybavenie', 'mapa', 'hypoteka', 'makler', 'zaujem'];
begin
  perform _over_admin();
  if jsonb_typeof(p->'bloky') is distinct from 'array' or jsonb_array_length(p->'bloky') > 30 then
    raise exception 'Neplatné poradie častí karty.' using errcode = '22023';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'stlpec', stlpec, 'zap', zap) order by ord), '[]'::jsonb) into v_bloky
  from (select distinct on (b->>'id') b->>'id' as id,
               case when b->>'stlpec' = 'bok' then 'bok' else 'hlavny' end as stlpec,
               case when b->>'id' = 'zaklad' then true else coalesce(b->>'zap', 'true') <> 'false' end as zap,
               ord
        from jsonb_array_elements(p->'bloky') with ordinality as t(b, ord)
        where jsonb_typeof(b) = 'object' and b->>'id' = any(POVOLENE)
        order by b->>'id', ord) x;
  v_urok := case when (v_m->>'urok') ~ '^\d{1,2}(\.\d{1,2})?$' then (v_m->>'urok')::numeric end;
  v := jsonb_build_object('bloky', v_bloky,
    'moznosti', jsonb_build_object(
      'termin', coalesce(v_m->>'termin', 'true') <> 'false',
      'dalsie', coalesce(v_m->>'dalsie', 'true') <> 'false',
      'zdielat', coalesce(v_m->>'zdielat', 'true') <> 'false',
      'urok', least(10, greatest(0.5, coalesce(v_urok, 3.9)))),
    'vzhlad', jsonb_build_object(
      'titulka', coalesce(v_z->>'titulka', '') = 'true',
      'titVyska', case when v_z->>'titVyska' = 'vysoka' then 'vysoka' else 'stredna' end,
      'titStried', coalesce(v_z->>'titStried', '') = 'true',
      'titVideo', coalesce(v_z->>'titVideo', '') = 'true',
      'anim', case when v_z->>'anim' in ('jemne', 'vyrazne') then v_z->>'anim' else 'ziadne' end,
      'galeria', case when v_z->>'galeria' = 'mozaika' then 'mozaika' else 'pas' end,
      'ikony', coalesce(v_z->>'ikony', '') = 'true',
      'rohy', case when v_z->>'rohy' in ('hranate', 'oble') then v_z->>'rohy' else 'makke' end,
      'karty', case when v_z->>'karty' = 'tien' then 'tien' else 'ram' end,
      'lista', coalesce(v_z->>'lista', '') = 'true'),
    'farby', _farby_karty(p->'farby'),
    'upravil', auth.uid(), 'upravene', now());
  perform _nk_ulozit('karta_ponuky', (v::text)::text);
  return v - 'upravil';
end $function$;
