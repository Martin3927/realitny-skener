-- Dokumenty ako prepínač makléra (migrácia 175). Spúšťa testy/spusti_testy.sh.
\set ON_ERROR_STOP on

insert into dokumenty_rubriky (id, kancelaria_id, nazov, popis, ikona, poradie) overriding system value values (9101, 1, 'Manuál', '', 'kniha', 1) on conflict do nothing;
insert into dokumenty (id, kancelaria_id, rubrika_id, nazov, cesta, velkost, strany, poradie) overriding system value
  values (9201, 1, 9101, 'Návod', '1/test-pravo-0001.pdf', 1000, 3, 1) on conflict do nothing;

do $$ begin
  assert (select 'dokumenty' = any(pristup) from makleri where id = '22222222-2222-2222-2222-222222222222'), 'nový maklér nemá Dokumenty zapnuté predvolene';
end $$;

-- 1) so zapnutým právom maklér číta podrubriky, dokumenty aj súbor
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
do $$ begin
  assert (select count(*) from dokumenty_rubriky where id = 9101) = 1, 'maklér s právom nevidí podrubriku';
  assert (select count(*) from dokumenty where id = 9201) = 1, 'maklér s právom nevidí dokument';
  assert _dokument_subor('1/test-pravo-0001.pdf', false), 'maklér s právom nesmie čítať súbor';
  assert not _dokument_subor('1/test-pravo-0001.pdf', true), 'maklér nesmie zapisovať';
end $$;

-- 2) admin právo vypne – maklér nevidí nič, súbor neprečíta; nepovolené právo sa odmietne
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
select nastavit_pristup_maklera('22222222-2222-2222-2222-222222222222', array_remove((select pristup from makleri where id = '22222222-2222-2222-2222-222222222222'), 'dokumenty'));
do $$ begin
  perform nastavit_pristup_maklera('22222222-2222-2222-2222-222222222222', array['dokumenty', 'nieco']);
  assert false, 'neznáma sekcia prešla';
exception when raise_exception then null;
end $$;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
do $$ begin
  assert (select count(*) from dokumenty_rubriky) = 0, 'maklér bez práva vidí podrubriky';
  assert (select count(*) from dokumenty) = 0, 'maklér bez práva vidí dokumenty';
  assert not _dokument_subor('1/test-pravo-0001.pdf', false), 'maklér bez práva číta súbor';
end $$;

-- 3) admin vidí vždy; po zapnutí maklér znova vidí
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
do $$ begin
  assert (select count(*) from dokumenty where id = 9201) = 1, 'admin nevidí dokument';
  assert _dokument_subor('1/test-pravo-0001.pdf', true), 'admin nesmie zapisovať';
end $$;
select nastavit_pristup_maklera('22222222-2222-2222-2222-222222222222', array_append((select pristup from makleri where id = '22222222-2222-2222-2222-222222222222'), 'dokumenty'));
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
do $$ begin
  assert (select count(*) from dokumenty where id = 9201) = 1, 'po zapnutí maklér nevidí dokument';
end $$;
reset role;

-- 4) jednorazové upozornenie z migrácie (časť 4): makléri áno, admin nie, e-mail nie
delete from pripomienky;
-- celá migrácia ešte raz (je opakovateľná) – teraz už s nahratým dokumentom, takže časť 4 upozorní
\o /dev/null
\ir ../../supabase/migrations/175_dokumenty_pravo.sql
\o
do $$ begin
  assert (select count(*) from pripomienky where poznamka like '📄 V Týpkovi pribudli Dokumenty%') = 2, 'upozornenie nedostali dvaja makléri';
  assert not exists (select 1 from pripomienky where makler_id = '11111111-1111-1111-1111-111111111111'), 'upozornenie dostal aj administrátor';
  assert not exists (select 1 from pripomienky where poznamka like '📄%' and (email_odoslany is null or push_odoslany is null)), 'upozornenie by šlo e-mailom alebo druhýkrát do mobilu';
end $$;

delete from dokumenty where id = 9201; delete from dokumenty_rubriky where id = 9101; delete from pripomienky;
select 'Dokumenty ako prepínač makléra – v poriadku';
