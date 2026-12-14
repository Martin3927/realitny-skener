-- =====================================================================
-- 196: Povinné školenie zapínané pri maklérovi (14. 12. 2026, používateľ: „Pridaj možnosť zapínať maklérom zvlášť“)
--  * v Makléroch pri každom maklérovi zoznam testov, ktoré sa dajú určiť ako povinné (zaradené za lekciou),
--    s prepínačom a stavom (číta / prečítané / splnené); zapína a vypína sa tými istými funkciami ako v Dokumentoch
-- =====================================================================
create or replace function public.skolenie_povinne_makler(p_makler uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_kanc bigint := _dokumenty_admin();
begin
  if not exists (select 1 from makleri where id = p_makler and kancelaria_id = v_kanc) then raise exception 'Maklér sa nenašiel.'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'test_id', t.id, 'nazov', t.nazov, 'lekcia', d.nazov, 'rubrika', r.nazov, 'zamknuta', r.zamknuta,
      'min_body', t.min_body, 'max_body', (select coalesce(sum(jsonb_array_length(q->'m')), 0) from jsonb_array_elements(t.otazky) q),
      'priradene', pv.priradene, 'precital', pv.precital, 'splnene', pv.splnene,
      'pokusov', case when pv.id is null then 0 else (select count(*) from skolenie_pokusy p where p.test_id = t.id and p.makler_id = p_makler and p.odovzdane is not null and p.zaciatok >= pv.priradene) end,
      'najlepsie', case when pv.id is null then null else (select max(p.body) from skolenie_pokusy p where p.test_id = t.id and p.makler_id = p_makler and p.odovzdane is not null and p.zaciatok >= pv.priradene) end,
      'precitane_po', case when pv.id is null then null else (select max(c.max_strana) from dokumenty_citanie c where c.dokument_id = d.id and c.makler_id = p_makler and c.zaciatok >= pv.cital_od) end
    ) order by r.poradie, d.poradie, t.id)
    from skolenie_testy t join dokumenty d on d.id = t.dokument_id join dokumenty_rubriky r on r.id = t.rubrika_id
    left join skolenie_povinne pv on pv.test_id = t.id and pv.makler_id = p_makler
    where t.kancelaria_id = v_kanc), '[]'::jsonb);
end $$;
revoke execute on function public.skolenie_povinne_makler(uuid) from public, anon;
grant execute on function public.skolenie_povinne_makler(uuid) to authenticated;
