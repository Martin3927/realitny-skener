-- =====================================================================
-- 162: Prebiehajúce obchody – v krokoch je všetko od začiatku
--  * nové odkliky pred AML: Dohoda o sprostredkovaní (stĺpec sprostredkovanie), Rezervačná dohoda (stĺpec rezervacna,
--    pri odkliknutí doplní dnešný dátum podpisu) a Financovanie vyriešené (kroky.fin_hotove; pri prenájme sa nepoužíva)
--  * fáza obchodu sa odvodí z krokov oboma smermi: rezervačná dohoda → Rezervácia, financovanie → Financovanie,
--    zmluva / kúpna cena → Kúpna zmluva, vklad / kataster → Kataster, odovzdanie → Odovzdanie (pri predaji po rozhodnutí katastra)
--  * postupnosť z migrácie 160 ostáva; AML, recenzia a dohoda o sprostredkovaní fázu nemenia
-- =====================================================================
create or replace function public.obchod_krok(p_id bigint, p_krok text, p_hotovo boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare o obchody; v_k jsonb; v_min text; v_pred text; v_po text; v_h boolean := coalesce(p_hotovo, false); v_rez boolean;
  v_poradie text[] := array['dohoda', 'rezervacia', 'financovanie', 'zmluvy', 'kataster', 'odovzdanie'];
begin
  perform _over_aktivny();
  if p_krok is null or p_krok not in ('sprostredkovanie', 'rezervacna', 'fin_hotove', 'aml', 'navrh_kz', 'podpis_kz', 'kupna_cena', 'vklad', 'kataster', 'odovzdanie', 'recenzia') then raise exception 'Neznámy krok.'; end if;
  select * into o from obchody where id = p_id for update;
  if not found or o.kancelaria_id <> aktivna_kancelaria() or not smie_obchody() then raise exception 'Obchod sa nenašiel.'; end if;
  if not (ja_admin() or o.makler_id = auth.uid()) then raise exception 'Kroky odkliká maklér obchodu alebo administrátor.' using errcode = '42501'; end if;
  if o.stav in ('dokonceny', 'zruseny') then raise exception 'Obchod je už uzavretý – kroky sa nedajú meniť.'; end if;
  if o.transakcia = 'prenajom' and p_krok in ('vklad', 'kataster', 'fin_hotove') then raise exception 'Pri prenájme sa tento krok nepoužíva.'; end if;

  v_rez := o.rezervacna;
  if p_krok = 'sprostredkovanie' then
    update obchody set sprostredkovanie = v_h, upravene = now() where id = p_id;
    return (select to_jsonb(x) from obchody x where x.id = p_id);
  elsif p_krok = 'rezervacna' then
    update obchody set rezervacna = v_h, rezervacna_datum = case when v_h then coalesce(rezervacna_datum, (now() at time zone 'Europe/Bratislava')::date) else rezervacna_datum end, upravene = now() where id = p_id;
    v_rez := v_h; v_k := o.kroky;
  else
    -- postupnosť: kúpna cena až po podpise zmluvy, návrh na vklad až po vyplatení kúpnej ceny, rozhodnutie katastra až po návrhu na vklad
    if v_h and not (o.kroky ? p_krok) then
      v_pred := case p_krok when 'kupna_cena' then 'podpis_kz' when 'vklad' then 'kupna_cena' when 'kataster' then 'vklad' end;
      if v_pred is not null and not (o.kroky ? v_pred) then
        raise exception 'Najprv odklikni krok „%“.', case v_pred
          when 'podpis_kz' then case when o.transakcia = 'prenajom' then 'Podpísaná nájomná zmluva' else 'Podpísaná kúpna zmluva' end
          when 'kupna_cena' then 'Vyplatená kúpna cena' else 'Podaný návrh na vklad' end;
      end if;
    elsif not v_h and o.kroky ? p_krok then
      v_po := case p_krok when 'podpis_kz' then 'kupna_cena' when 'kupna_cena' then 'vklad' when 'vklad' then 'kataster' end;
      if v_po is not null and o.kroky ? v_po then
        raise exception 'Najprv zruš neskorší krok „%“.', case v_po
          when 'kupna_cena' then case when o.transakcia = 'prenajom' then 'Zaplatená zábezpeka a nájom' else 'Vyplatená kúpna cena' end
          when 'vklad' then 'Podaný návrh na vklad' else 'Rozhodnutie katastra' end;
      end if;
    end if;
    v_k := case when v_h then o.kroky || jsonb_build_object(p_krok, coalesce(o.kroky->>p_krok, to_char(now() at time zone 'Europe/Bratislava', 'YYYY-MM-DD')))
                else o.kroky - p_krok end;
    update obchody set kroky = v_k, upravene = now() where id = p_id;
  end if;

  -- fáza podľa toho, čo je odkliknuté
  v_min := case
    when v_k ? 'odovzdanie' and (o.transakcia = 'prenajom' or v_k ? 'kataster') then 'odovzdanie'
    when v_k ?| array['vklad', 'kataster'] then 'kataster'
    when v_k ?| array['navrh_kz', 'podpis_kz', 'kupna_cena'] then 'zmluvy'
    when v_k ? 'fin_hotove' then 'financovanie'
    when v_rez then 'rezervacia'
    else 'dohoda' end;
  if v_h and array_position(v_poradie, v_min) > coalesce(array_position(v_poradie, o.stav), 0) then
    perform ulozit_obchod(jsonb_build_object('id', p_id, 'stav', v_min));
  elsif not v_h and p_krok not in ('aml', 'recenzia') and array_position(v_poradie, v_min) < array_position(v_poradie, o.stav) then
    perform ulozit_obchod(jsonb_build_object('id', p_id, 'stav', v_min));
  end if;
  return (select to_jsonb(x) from obchody x where x.id = p_id);
end $$;
revoke execute on function public.obchod_krok(bigint, text, boolean) from public, anon;
grant execute on function public.obchod_krok(bigint, text, boolean) to authenticated;
