-- D-148 (migration 28) : index couvrant la clé étrangère messaging.typing.user_id (suppression de compte rapide).
-- Additive : un index, aucune donnée modifiée.
create index if not exists typing_user_id_idx on messaging.typing (user_id);
