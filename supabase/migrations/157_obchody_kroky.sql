-- =====================================================================
-- 157: Prebiehajúce obchody – odkliky krokov a oznámenie kolegom pri úspešnom uzavretí
--  * kroky (obchody.kroky = {kľúč: dátum}): návrh kúpnej zmluvy, podpísaná kúpna zmluva, vyplatená kúpna cena,
--    podaný návrh na vklad, rozhodnutie katastra, odovzdanie nehnuteľnosti, žiadosť o recenziu
--    (pri prenájme bez vkladu a katastra); poradie nie je povinné – odovzdanie môže byť aj pred rozhodnutím katastra
--  * odkliknutý krok posunie stav obchodu dopredu (nikdy nie späť): zmluva / kúpna cena → Kúpna zmluva,
--    vklad / kataster → Kataster, odovzdanie → Odovzdanie (pri predaji až po rozhodnutí katastra)
--  * úspešne uzavretý obchod (stav dokonceny) oznámi tímový chat (s konfetami) a upozornenie do mobilu kolegom kancelárie
-- =====================================================================
alter table public.obchody add column if not exists kroky jsonb not null default '{}';
alter table public.obchody drop constraint if exists obchody_kroky_objekt;
alter table public.obchody add constraint obchody_kroky_objekt check (jsonb_typeof(kroky) = 'object' and length(kroky::text) <= 1000);

create or replace function public.obchod_krok(p_id bigint, p_krok text, p_hotovo boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare o obchody; v_k jsonb; v_min text;
  v_poradie text[] := array['dohoda', 'rezervacia', 'financovanie', 'zmluvy', 'kataster', 'odovzdanie'];
begin
  perform _over_aktivny();
  if p_krok is null or p_krok not in ('navrh_kz', 'podpis_kz', 'kupna_cena', 'vklad', 'kataster', 'odovzdanie', 'recenzia') then raise exception 'Neznámy krok.'; end if;
  select * into o from obchody where id = p_id for update;
  if not found or o.kancelaria_id <> aktivna_kancelaria() or not smie_obchody() then raise exception 'Obchod sa nenašiel.'; end if;
  if not (ja_admin() or o.makler_id = auth.uid()) then raise exception 'Kroky odkliká maklér obchodu alebo administrátor.' using errcode = '42501'; end if;
  if o.stav in ('dokonceny', 'zruseny') then raise exception 'Obchod je už uzavretý – kroky sa nedajú meniť.'; end if;
  if o.transakcia = 'prenajom' and p_krok in ('vklad', 'kataster') then raise exception 'Pri prenájme sa tento krok nepoužíva.'; end if;

  v_k := case when coalesce(p_hotovo, false)
              then o.kroky || jsonb_build_object(p_krok, coalesce(o.kroky->>p_krok, to_char(now() at time zone 'Europe/Bratislava', 'YYYY-MM-DD')))
              else o.kroky - p_krok end;
  update obchody set kroky = v_k, upravene = now() where id = p_id;

  -- stav obchodu sa posunie dopredu podľa odkliknutých krokov (cez ulozit_obchod – zmení aj stav ponuky)
  if coalesce(p_hotovo, false) then
    v_min := case
      when v_k ? 'odovzdanie' and (o.transakcia = 'prenajom' or v_k ? 'kataster') then 'odovzdanie'
      when v_k ?| array['vklad', 'kataster'] then 'kataster'
      when v_k ?| array['navrh_kz', 'podpis_kz', 'kupna_cena'] then 'zmluvy' end;
    if v_min is not null and array_position(v_poradie, v_min) > coalesce(array_position(v_poradie, o.stav), 0) then
      perform ulozit_obchod(jsonb_build_object('id', p_id, 'stav', v_min));
    end if;
  end if;
  return (select to_jsonb(x) from obchody x where x.id = p_id);
end $$;
revoke execute on function public.obchod_krok(bigint, text, boolean) from public, anon;
grant execute on function public.obchod_krok(bigint, text, boolean) to authenticated;

-- úspešne uzavretý obchod → tímový chat (typ „uspech“ = konfety) + upozornenie do mobilu kolegom
create or replace function public._obchod_uzavrety() returns trigger
language plpgsql security definer set search_path = public as $$
declare m makleri; t text; komu uuid[];
begin
  if new.stav <> 'dokonceny' or (tg_op = 'UPDATE' and old.stav = 'dokonceny') then return new; end if;
  select * into m from makleri where id = coalesce(new.makler_id, auth.uid());
  if not found then return new; end if;
  t := '🎉 ' || _osl(m) || case when _rod(m) = 'zena' then ' úspešne uzavrela' else ' úspešne uzavrel' end || ' obchod' ||
       case when new.transakcia = 'prenajom' then ' (prenájom)' else '' end || ': ' || left(new.nazov, 120) || '! Gratulujeme 👏';
  insert into spravy (makler_id, text, typ, kluc, kancelaria_id) values (null, t, 'uspech', 'obchod:' || new.id, new.kancelaria_id)
  on conflict do nothing;
  if found then
    komu := array(select x.id from makleri x where x.aktivny and x.kancelaria_id = new.kancelaria_id and x.id is distinct from auth.uid()
                    and (x.rola = 'admin' or 'chat' = any(x.pristup)));
    if cardinality(komu) > 0 then
      perform _push_zaradit(komu, 'spravy', '🎉 Úspešne uzavretý obchod', t, './#chat', 'typek-obchod-' || new.id);
    end if;
  end if;
  return new;
exception when others then
  raise warning '_obchod_uzavrety: %', sqlerrm;
  return new;
end $$;
revoke execute on function public._obchod_uzavrety() from public, anon, authenticated;
drop trigger if exists obchod_uzavrety on public.obchody;
create trigger obchod_uzavrety after insert or update of stav on public.obchody for each row execute function public._obchod_uzavrety();
