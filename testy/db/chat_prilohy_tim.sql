-- Fotka do tímového chatu (migrácia 177): priečinok kancelárie tim/k<kancelária>/ prejde, cudzí ani starý nie.
-- Spúšťa testy/spusti_testy.sh.
\set ON_ERROR_STOP on

-- súbory, ako ich nahrá aplikácia (Jana je v kancelárii 1)
insert into storage.buckets (id, name) values ('chat-prilohy', 'chat-prilohy') on conflict do nothing;
insert into storage.objects (bucket_id, name, owner_id, metadata) values
  ('chat-prilohy', 'tim/k1/aaaaaaaa-0000-4000-8000-000000000001.jpg', '22222222-2222-2222-2222-222222222222', '{"mimetype":"image/jpeg","size":120000}'),
  ('chat-prilohy', 'tim/k1/aaaaaaaa-0000-4000-8000-000000000001-n.jpg', '22222222-2222-2222-2222-222222222222', '{"mimetype":"image/jpeg","size":20000}'),
  ('chat-prilohy', 'tim/k2/aaaaaaaa-0000-4000-8000-000000000002.jpg', '22222222-2222-2222-2222-222222222222', '{"mimetype":"image/jpeg","size":120000}'),
  ('chat-prilohy', 'tim/aaaaaaaa-0000-4000-8000-000000000003.jpg', '22222222-2222-2222-2222-222222222222', '{"mimetype":"image/jpeg","size":120000}');

set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);

-- 1) fotka z vlastnej kancelárie sa odošle aj s náhľadom a rozmermi
select poslat_spravu('Fotka z obhliadky', '[{"cesta":"tim/k1/aaaaaaaa-0000-4000-8000-000000000001.jpg","nazov":"Snímka.jpg","w":1920,"h":1080,"nahlad":"tim/k1/aaaaaaaa-0000-4000-8000-000000000001-n.jpg"}]'::jsonb);

-- 2) priečinok inej kancelárie a starý priečinok bez kancelárie neprejdú
do $$ begin
  perform poslat_spravu('', '[{"cesta":"tim/k2/aaaaaaaa-0000-4000-8000-000000000002.jpg","nazov":"cudzia.jpg"}]'::jsonb);
  assert false, 'prešla fotka z priečinka inej kancelárie';
exception when raise_exception then null;
end $$;
do $$ begin
  perform poslat_spravu('', '[{"cesta":"tim/aaaaaaaa-0000-4000-8000-000000000003.jpg","nazov":"stara.jpg"}]'::jsonb);
  assert false, 'prešla fotka zo starého priečinka bez kancelárie';
exception when raise_exception then null;
end $$;
reset role;

do $$ declare p jsonb; begin
  select s.prilohy into p from spravy s where s.makler_id = '22222222-2222-2222-2222-222222222222' and s.text = 'Fotka z obhliadky'
    order by s.id desc limit 1;
  assert p is not null and jsonb_array_length(p) = 1, 'správa s fotkou sa neuložila';
  assert p->0->>'cesta' = 'tim/k1/aaaaaaaa-0000-4000-8000-000000000001.jpg', 'zlá cesta fotky';
  assert p->0->>'nahlad' = 'tim/k1/aaaaaaaa-0000-4000-8000-000000000001-n.jpg', 'chýba náhľad fotky';
  assert p->0->>'typ' = 'image/jpeg' and (p->0->>'w')::int = 1920, 'chýba typ alebo rozmer fotky';
end $$;
