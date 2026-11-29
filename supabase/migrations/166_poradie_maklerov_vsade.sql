-- 166: poradie maklérov z Týpka platí všade – web kancelárie ho dostane pri každom maklérovi (má prednosť pred poradím v editore webu)
-- a „Vyhľadajte makléra“ na Týpkových nehnuteľnostiach radí maklérov podľa neho (potom podľa počtu ponúk)
CREATE OR REPLACE FUNCTION public._verejny_web_kancelarie(w weby, v_obsah jsonb, v_nahlad boolean)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select jsonb_build_object(
    'druh', 'kancelaria', 'adresa', w.adresa, 'domena', case when w.domena_pripojena is not null then w.domena end,
    'web', v_obsah, 'nahlad', v_nahlad, 'zverejnene_kedy', w.zverejnene_kedy,
    'ponuky', coalesce((select jsonb_agg(((_web_ponuka(n) - 'makler' - 'popis' - 'vybavenie' - 'specialne') || jsonb_build_object('makler_id', n.makler_id, 'slug', _slug_ponuky(n)))
                                         order by (n.stav = 'aktivne') desc, n.exkluzivne desc, n.upravene desc)
                        from nehnutelnosti n join makleri m on m.id = n.makler_id and m.aktivny
                        where n.stav in ('aktivne', 'rezervovane') and n.web_kancelarie and n.kancelaria_id = w.kancelaria_id), '[]'::jsonb),
    'predane', coalesce((select jsonb_agg(x order by x->>'upravene' desc) from (
                          select ((_web_ponuka(n) - 'makler' - 'popis' - 'vybavenie' - 'specialne') || jsonb_build_object('makler_id', n.makler_id, 'slug', _slug_ponuky(n))) as x
                          from nehnutelnosti n join makleri m on m.id = n.makler_id
                          where n.stav = 'predane' and n.web_kancelarie and n.kancelaria_id = w.kancelaria_id and n.upravene > now() - interval '3 years'
                          order by n.upravene desc limit 36) t), '[]'::jsonb),
    'makleri', coalesce((select jsonb_agg(verejny_makler(m.id) || jsonb_build_object('poradie', m.poradie, 'admin', m.rola = 'admin', 'obce', to_jsonb(coalesce(m.obce, '{}')),
                           'slug', _web_adresa(m.meno),
                           'web', (select jsonb_build_object('adresa', x.adresa, 'domena', case when x.domena_pripojena is not null then x.domena end)
                                   from weby x where x.makler_id = m.id and not x.kancelaria and x.zverejnene is not null))
                         order by m.poradie nulls last, m.meno) from makleri m where m.aktivny and m.kancelaria_id = w.kancelaria_id), '[]'::jsonb),
    'recenzie', verejne_recenzie(null, w.kancelaria_id),
    'google', _nk('google_recenzie', w.kancelaria_id)::jsonb - 'place_id',
    'kancelaria', vzhlad_kancelarie(w.kancelaria_id), 'kancelaria_id', w.kancelaria_id)
$function$;

CREATE OR REPLACE FUNCTION public.portal_makleri()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  with m as (
    select mk.*, w.adresa, w.domena, w.domena_pripojena, w.zverejnene as web,
      (select count(*) from nehnutelnosti n where n.makler_id = mk.id and _portal_viditelna(n)) as ponuk,
      coalesce((select k.slug from kancelarie k where k.id = mk.kancelaria_id), 'alpha') as kanc
    from makleri mk
    left join weby w on w.makler_id = mk.id and not w.kancelaria and w.zverejnene is not null
    where mk.aktivny
  )
  select jsonb_build_object(
    'makleri', coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
        'id', m.id, 'meno', _meno_cele(m.titul_pred, m.meno, m.titul_za), 'telefon', m.telefon, 'email', m.email,
        'foto', coalesce(case when m.foto like 'data:image/%' then m.foto end,
                         case when m.web->>'photo' ~ '^https://' then m.web->>'photo' end),
        'kancelaria', m.kanc, 'ponuk', m.ponuk,
        'oblast', nullif(left(btrim(coalesce(m.web->>'area', '')), 80), ''),
        'roky', case when (m.web->>'years') ~ '^\d{1,2}$' then (m.web->>'years')::int end,
        'web', case when m.web is not null then
                 case when m.domena is not null and m.domena_pripojena is not null then 'https://' || m.domena || '/'
                      else 'https://app.realitnytypek.sk/stranka.html?m=' || m.adresa end end))
      order by m.poradie nulls last, m.ponuk desc, m.meno) from m where m.ponuk > 0 or m.web is not null), '[]'::jsonb),
    'kancelarie', coalesce((select jsonb_object_agg(k, _portal_kancelaria(k)) from (select distinct kanc k from m where m.ponuk > 0 or m.web is not null) x), '{}'::jsonb))
$function$;
