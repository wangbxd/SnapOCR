-- Expand only the sample classifier. Existing grants, quotas and withdrawal rules apply.
alter table public.snapocr_eval_samples
    drop constraint snapocr_eval_samples_scene_tag_check,
    add constraint snapocr_eval_samples_scene_tag_check check (scene_tag in (
        'document', 'embossed', 'curved_pack', 'receipt', 'signage', 'translation',
        'photo_remove', 'photo_replace', 'photo_background', 'photo_global', 'photo_local'
    ));
