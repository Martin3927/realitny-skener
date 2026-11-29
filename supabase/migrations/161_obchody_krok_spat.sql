-- =====================================================================
-- 161: Prebiehajúce obchody – zrušený krok vráti aj fázu obchodu
--  * doteraz odkliky posúvali stav len dopredu; po zrušení krokov ostala fáza (a s ňou percentá) vysoko
--  * po zrušení kroku sa fáza prepočíta z toho, čo ostalo odkliknuté; bez krokov zmluvy sa vráti na Financovanie
--  * AML a recenzia fázu nemenia; fázy pred Kúpnou zmluvou (nastavené ručne) sa nemenia
-- =====================================================================
create or replace function public.obchod_krok(p_id bigint, p_krok text, p_hotovo boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare o obchody; v_k jsonb; v_min text; v_pred text; v_po text;
  v_poradie text[] := array['dohoda', 'rezervacia', 'financovanie', 'zmluvy', 'kataster', 'odovzdanie'];
begin
  perform _over_aktivny();
  if p_krok is null or p_krok not in ('aml', 'navrh_kz', 'podpis_kz', 'kupna_cena', 'vklad', 'kataster', 'odovzdanie', 'recenzia') then raise exception 'Neznámy krok.'; end if;
  select * into o from obchody where id = p_id for update;
  if not found or o.kancelaria_id <> aktivna_kancelaria() or not smie_obchody() then raise exception 'Obchod sa nenašiel.'; end if;
  if not (ja_admin() or o.makler_id = auth.uid()) then raise exception 'Kroky odkliká maklér obchodu alebo administrátor.' using errcode = '42501'; end if;
  if o.stav in ('dokonceny', 'zruseny') then raise exception 'Obchod je už uzavretý – kroky sa nedajú meniť.'; end if;
  if o.transakcia = 'prenajom' and p_krok in ('vklad', 'kataster') then raise exception 'Pri prenájme sa tento krok nepoužíva.'; end if;

  -- postupnosť: kúpna cena až po podpise zmluvy, návrh na vklad až po vyplatení kúpnej ceny, rozhodnutie katastra až po návrhu na vklad
  -- (odovzdanie, AML, návrh zmluvy a recenzia sú voľné – odovzdať sa dá aj pred rozhodnutím katastra)
  if coalesce(p_hotovo, false) and not (o.kroky ? p_krok) then
    v_pred := case p_krok when 'kupna_cena' then 'podpis_kz' when 'vklad' then 'kupna_cena' when 'kataster' then 'vklad' end;
    if v_pred is not null and not (o.kroky ? v_pred) then
      raise exception 'Najprv odklikni krok „%“.', case v_pred
        when 'podpis_kz' then case when o.transakcia = 'prenajom' then 'Podpísaná nájomná zmluva' else 'Podpísaná kúpna zmluva' end
        when 'kupna_cena' then 'Vyplatená kúpna cena' else 'Podaný návrh na vklad' end;
    end if;
  elsif not coalesce(p_hotovo, false) and o.kroky ? p_krok then
    v_po := case p_krok when 'podpis_kz' then 'kupna_cena' when 'kupna_cena' then 'vklad' when 'vklad' then 'kataster' end;
    if v_po is not null and o.kroky ? v_po then
      raise exception 'Najprv zruš neskorší krok „%“.', case v_po
        when 'kupna_cena' then case when o.transakcia = 'prenajom' then 'Zaplatená zábezpeka a nájom' else 'Vyplatená kúpna cena' end
        when 'vklad' then 'Podaný návrh na vklad' else 'Rozhodnutie katastra' end;
    end if;
  end if;

  v_k := case when coalesce(p_hotovo, false)
              then o.kroky || jsonb_build_object(p_krok, coalesce(o.kroky->>p_krok, to_char(now() at time zone 'Europe/Bratislava', 'YYYY-MM-DD')))
              else o.kroky - p_krok end;
  update obchody set kroky = v_k, upravene = now() where id = p_id;

  if coalesce(p_hotovo, false) then
    v_min := case
      when v_k ? 'odovzdanie' and (o.transakcia = 'prenajom' or v_k ? 'kataster') then 'odovzdanie'
      when v_k ?| array['vklad', 'kataster'] then 'kataster'
      when v_k ?| array['navrh_kz', 'podpis_kz', 'kupna_cena'] then 'zmluvy' end;
    if v_min is not null and array_position(v_poradie, v_min) > coalesce(array_position(v_poradie, o.stav), 0) then
      perform ulozit_obchod(jsonb_build_object('id', p_id, 'stav', v_min));
    end if;
  elsif p_krok not in ('aml', 'recenzia') and o.stav in ('zmluvy', 'kataster', 'odovzdanie') then
    -- zrušený krok vráti fázu späť podľa toho, čo ostalo odkliknuté (bez krokov zmluvy späť na Financovanie)
    v_min := coalesce(case
      when v_k ? 'odovzdanie' and (o.transakcia = 'prenajom' or v_k ? 'kataster') then 'odovzdanie'
      when v_k ?| array['vklad', 'kataster'] then 'kataster'
      when v_k ?| array['navrh_kz', 'podpis_kz', 'kupna_cena'] then 'zmluvy' end, 'financovanie');
    if array_position(v_poradie, v_min) < array_position(v_poradie, o.stav) then
      perform ulozit_obchod(jsonb_build_object('id', p_id, 'stav', v_min));
    end if;
  end if;
  return (select to_jsonb(x) from obchody x where x.id = p_id);
end $$;
revoke execute on function public.obchod_krok(bigint, text, boolean) from public, anon;
grant execute on function public.obchod_krok(bigint, text, boolean) to authenticated;
