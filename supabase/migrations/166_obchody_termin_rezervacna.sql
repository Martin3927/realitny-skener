-- =====================================================================
-- 166: Prebiehajúce obchody – termín do kalendára aj pri rezervačnej dohode
--  * obchod_termin prijíma krok „rezervacna“ → udalosť „Podpis rezervačnej dohody“ (typ podpis) v kalendári makléra obchodu
--  * do kedy rezervačná dohoda platí (rezervacna_do) sa nastavuje priamo pri kroku cez ulozit_obchod – bez zmeny databázy
-- =====================================================================
create or replace function public.obchod_termin(p_id bigint, p_krok text, p_cas timestamptz, p_miesto text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare o obchody; v_uid bigint; v_kto uuid; v_nazov text; v_pozn text; v_uc uuid[] := '{}'; v_t jsonb;
begin
  perform _over_aktivny();
  if p_krok is null or p_krok not in ('rezervacna', 'podpis_kz', 'odovzdanie') then raise exception 'Termín sa dá zadať pri rezervačnej dohode, podpise zmluvy a odovzdaní.'; end if;
  select * into o from obchody where id = p_id for update;
  if not found or o.kancelaria_id <> aktivna_kancelaria() or not smie_obchody() then raise exception 'Obchod sa nenašiel.'; end if;
  if not (ja_admin() or o.makler_id = auth.uid()) then raise exception 'Termín zadá maklér obchodu alebo administrátor.' using errcode = '42501'; end if;
  if o.stav in ('dokonceny', 'zruseny') then raise exception 'Obchod je už uzavretý.'; end if;
  if p_cas is not null and p_cas < now() - interval '1 day' then raise exception 'Termín je v minulosti.'; end if;

  v_uid := nullif(o.terminy->p_krok->>'udalost_id', '')::bigint;
  if p_cas is null then
    if v_uid is not null then
      update udalosti set zrusene = now() where id = v_uid and zrusene is null;
      update pripomienky set zrusena = now() where udalost_id = v_uid and hotovo is null and zrusena is null;
    end if;
    update obchody set terminy = terminy - p_krok, upravene = now() where id = p_id;
    return (select to_jsonb(x) from obchody x where x.id = p_id);
  end if;

  -- udalosť patrí maklérovi obchodu; keď termín zadá administrátor, je na nej ako účastník
  v_kto := coalesce((select id from makleri where id = o.makler_id and aktivny), auth.uid());
  if auth.uid() is distinct from v_kto then v_uc := array[auth.uid()]; end if;
  v_nazov := left(case when p_krok = 'rezervacna' then '✍️ Podpis rezervačnej dohody – '
                       when p_krok = 'podpis_kz'
                       then '✍️ Podpis ' || case when o.transakcia = 'prenajom' then 'nájomnej' else 'kúpnej' end || ' zmluvy – '
                       else '🔑 Odovzdanie nehnuteľnosti – ' end || o.nazov, 140);
  v_pozn := nullif(concat_ws(' · ', 'Prebiehajúci obchod', 'predávajúci ' || o.predavajuci_meno, 'kupujúci ' || o.kupujuci_meno), 'Prebiehajúci obchod');
  if v_uid is not null and exists (select 1 from udalosti where id = v_uid and zrusene is null) then
    update udalosti set nazov = v_nazov, zaciatok = p_cas, koniec = p_cas + interval '1 hour', cely_den = false,
      miesto = nullif(left(trim(coalesce(p_miesto, '')), 200), ''), poznamka = v_pozn, nehnutelnost_id = o.nehnutelnost_id
    where id = v_uid;
  else
    insert into udalosti (makler_id, nazov, zaciatok, koniec, typ, miesto, poznamka, nehnutelnost_id, ucastnici, kancelaria_id)
    values (v_kto, v_nazov, p_cas, p_cas + interval '1 hour', case when p_krok in ('podpis_kz', 'rezervacna') then 'podpis' else 'stretnutie' end,
            nullif(left(trim(coalesce(p_miesto, '')), 200), ''), v_pozn, o.nehnutelnost_id, v_uc, o.kancelaria_id)
    returning id into v_uid;
  end if;
  perform _upozornenia_udalosti(v_uid);
  v_t := jsonb_build_object('cas', p_cas, 'miesto', nullif(left(trim(coalesce(p_miesto, '')), 200), ''), 'udalost_id', v_uid);
  update obchody set terminy = terminy || jsonb_build_object(p_krok, jsonb_strip_nulls(v_t)), upravene = now() where id = p_id;
  return (select to_jsonb(x) from obchody x where x.id = p_id);
end $$;
revoke execute on function public.obchod_termin(bigint, text, timestamptz, text) from public, anon;
grant execute on function public.obchod_termin(bigint, text, timestamptz, text) to authenticated;
