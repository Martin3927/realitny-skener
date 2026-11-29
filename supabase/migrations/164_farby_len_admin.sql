-- Farby a štýl aplikácie mení len administrátor kancelárie (29. 11. 2026) – celý tím má jednotný vzhľad.
--  • nastavit_moje_farby: vlastné farby a štýl si uloží len administrátor; ostatní makléri si môžu svoje staré
--    vlastné farby iba zrušiť (vrátia sa k farbám kancelárie). Svetlý / tmavý režim sa ukladá v zariadení, nie tu.
--  • nastavit_farby_timu s voľbou „zmeniť aj tým, čo majú vlastné“ zruší vlastné farby len v tej istej kancelárii
--    (doteraz to siahlo na maklérov všetkých kancelárií).
--  • Staré vlastné farby maklérov, ktorí nie sú administrátori, sa nemažú – aplikácia ich len nepoužíva.

create or replace function public.nastavit_moje_farby(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_schema text := nullif(p->>'schema', '');
  v_farba text := nullif(p->>'farba', '');
  v_styl text := nullif(p->>'styl', '');
  v jsonb;
begin
  if auth.uid() is null then raise exception 'Nie ste prihlásený.' using errcode = '42501'; end if;
  if v_schema is null and v_styl is null then
    update makleri set farby = null where id = auth.uid();
    return null;
  end if;
  if not ja_admin() then
    raise exception 'Farby a štýl aplikácie mení len administrátor kancelárie.' using errcode = '42501';
  end if;
  if v_styl is not null and v_styl not in ('klasicky', 'editor') then raise exception 'Neznámy štýl aplikácie.'; end if;
  if v_schema is not null then perform _over_farby(v_schema, v_farba); end if;
  v := jsonb_strip_nulls(jsonb_build_object('schema', v_schema, 'farba', case when v_schema = 'vlastna' then v_farba end, 'styl', v_styl));
  update makleri set farby = v where id = auth.uid();
  return v;
end $$;

create or replace function public.nastavit_farby_timu(p_schema text, p_farba text, p_prepisat boolean default false, p_styl text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_farba text := nullif(p_farba, '');
  v_styl text := nullif(p_styl, '');
  v jsonb;
  n int := 0;
begin
  perform _over_admin();
  perform _over_farby(p_schema, v_farba);
  if v_styl is not null and v_styl not in ('klasicky', 'editor') then raise exception 'Neznámy štýl aplikácie.'; end if;
  v := coalesce((_nk('vzhlad')::jsonb), '{}'::jsonb)
    || jsonb_build_object('schema', p_schema, 'farba', case when p_schema = 'vlastna' then v_farba end, 'upravil', auth.uid(), 'upravene', now());
  if v_styl is not null then v := v || jsonb_build_object('styl', v_styl); end if;
  perform _nk_ulozit('vzhlad', (v::text)::text);
  if p_prepisat then
    update makleri set farby = null
    where id <> auth.uid() and farby is not null and kancelaria_id is not distinct from aktivna_kancelaria();
    get diagnostics n = row_count;
  end if;
  return jsonb_build_object('vzhlad', v - 'upravil', 'prepisane', n);
end $$;
