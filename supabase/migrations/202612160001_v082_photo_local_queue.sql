-- V0.8.2: Register photo_local learning slot in snapocr_learning and reconcile pending samples.
begin;

insert into public.snapocr_learning(scene, agent)
values ('photo_local', 'photo')
on conflict (scene) do nothing;

select public.snapocr_reconcile('photo_local');

commit;
