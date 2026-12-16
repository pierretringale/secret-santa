-- Santa Posch (Noël de la famille de Benji) : structure et fonctions, à côté de celles du Noël des Darons (schema.sql),
-- dans le même projet Supabase. Tables et fonctions distinctes : les deux tirages ne se mélangent pas.
-- Aucun prénom ici : ils s'insèrent par une requête directe dans l'éditeur SQL.
-- Principe : les tables ne sont jamais lisibles depuis le navigateur.
-- Le navigateur n'appelle que deux fonctions, liste_famille() et tirer_famille().

-- ---------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------

create table public.famille (
  id       smallint primary key,
  prenom   text not null unique,
  ordre    smallint not null,
  cible    text,                 -- le prénom tiré : la donnée secrète
  jeton    uuid unique,          -- identifiant du téléphone qui a tiré
  tire_le  timestamptz
);

create table public.famille_exclusions (
  a text not null references public.famille (prenom),
  b text not null references public.famille (prenom),
  primary key (a, b),
  check (a <> b)
);

alter table public.famille     enable row level security;
alter table public.famille_exclusions enable row level security;
-- Aucune policy : personne ne lit ni n'écrit ces tables via l'API.

revoke all on table public.famille     from public, anon, authenticated;
revoke all on table public.famille_exclusions from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- liste_famille() : les prénoms et s'ils ont déjà tiré. Jamais cible ni jeton.
-- ---------------------------------------------------------------------------

create or replace function public.liste_famille()
returns table (prenom text, deja_tire boolean)
language sql
stable
security definer
set search_path = ''
as $$
  select d.prenom, d.jeton is not null
  from public.famille d
  order by d.ordre;
$$;

-- ---------------------------------------------------------------------------
-- tirer_famille(p_prenom, p_jeton) : renvoie la cible d'un prénom, une seule fois,
-- puis seulement au téléphone (jeton) qui l'a tirée.
-- ---------------------------------------------------------------------------

create or replace function public.tirer_famille(p_prenom text, p_jeton uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ligne public.famille%rowtype;
begin
  -- Sans jeton, n'importe qui relirait n'importe quelle cible : on refuse.
  if p_jeton is null then
    raise exception 'JETON_MANQUANT';
  end if;

  -- 1. Prénom inconnu (la ligne est verrouillée jusqu'à la fin de l'appel)
  select * into v_ligne
  from public.famille
  where prenom = p_prenom
  for update;
  if not found then
    raise exception 'PRENOM_INCONNU';
  end if;

  -- 2. Tirage pas encore généré
  if v_ligne.cible is null then
    raise exception 'TIRAGE_PAS_PRET';
  end if;

  -- 3. Le même téléphone relit son résultat
  if v_ligne.jeton = p_jeton then
    return v_ligne.cible;
  end if;

  -- 4. Prénom déjà tiré par un autre téléphone
  if v_ligne.jeton is not null then
    raise exception 'DEJA_TIRE';
  end if;

  -- 5. Ce téléphone a déjà tiré pour un autre prénom
  if exists (select 1 from public.famille where jeton = p_jeton) then
    raise exception 'JETON_DEJA_UTILISE';
  end if;

  -- 6. Premier tirage : on attache le prénom à ce téléphone
  update public.famille
  set jeton = p_jeton, tire_le = now()
  where id = v_ligne.id;

  return v_ligne.cible;
exception
  -- Deux tirages simultanés avec le même jeton : la contrainte unique tranche.
  when unique_violation then
    raise exception 'JETON_DEJA_UTILISE';
end;
$$;

-- ---------------------------------------------------------------------------
-- generer_tirage_famille() : calcule toutes les cibles. Lancée à la main, une fois.
-- Mélange les prénoms, vérifie les règles, recommence (1 000 essais au plus).
-- ---------------------------------------------------------------------------

create or replace function public.generer_tirage_famille()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_prenoms text[];
  v_cibles  text[];
  v_n       int;
  v_essai   int := 0;
  v_ok      boolean;
  i         int;
begin
  if exists (select 1 from public.famille where jeton is not null) then
    raise exception 'TIRAGE_DEJA_COMMENCE';
  end if;

  select array_agg(d.prenom order by d.ordre) into v_prenoms from public.famille d;
  v_n := coalesce(array_length(v_prenoms, 1), 0);
  if v_n < 2 then
    raise exception 'TIRAGE_IMPOSSIBLE';
  end if;

  loop
    v_essai := v_essai + 1;
    if v_essai > 1000 then
      raise exception 'TIRAGE_IMPOSSIBLE';
    end if;

    -- Une permutation des prénoms : chacun reçoit une fois et offre une fois.
    select array_agg(p order by gen_random_uuid()) into v_cibles
    from unnest(v_prenoms) as p;

    v_ok := true;
    for i in 1 .. v_n loop
      if v_cibles[i] = v_prenoms[i]
         or exists (
           select 1 from public.famille_exclusions e
           where (e.a = v_prenoms[i] and e.b = v_cibles[i])
              or (e.a = v_cibles[i]  and e.b = v_prenoms[i])
         )
      then
        v_ok := false;
        exit;
      end if;
    end loop;

    exit when v_ok;
  end loop;

  update public.famille d
  set cible = t.cible
  from unnest(v_prenoms, v_cibles) as t (prenom, cible)
  where d.prenom = t.prenom;
end;
$$;

-- ---------------------------------------------------------------------------
-- liberer_famille(p_prenom) : détache un prénom pris par erreur. La cible ne change pas.
-- ---------------------------------------------------------------------------

create or replace function public.liberer_famille(p_prenom text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.famille
  set jeton = null, tire_le = null
  where prenom = p_prenom;
  if not found then
    raise exception 'PRENOM_INCONNU';
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- ajouter_famille(p_prenom, p_partenaire) : ajoute un participant après le début
-- des tirages, sans changer le résultat de ceux qui ont déjà tiré.
-- On choisit au hasard Y, qui n'a pas encore tiré ; le nouveau reprend la cible
-- de Y, et Y offre désormais au nouveau. Ne renvoie rien : aucune cible ne sort.
-- ---------------------------------------------------------------------------

create or replace function public.ajouter_famille(p_prenom text, p_partenaire text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_y public.famille%rowtype;
begin
  -- === ÉTAPE 1 : CONTRÔLES ===
  if exists (select 1 from public.famille where prenom = p_prenom) then
    raise exception 'PRENOM_DEJA_PRESENT';
  end if;
  if not exists (select 1 from public.famille)
     or exists (select 1 from public.famille where cible is null) then
    raise exception 'TIRAGE_PAS_PRET';
  end if;

  -- === ÉTAPE 2 : INSCRIPTION DU NOUVEAU ET DE SON COUPLE ===
  insert into public.famille (id, prenom, ordre)
  select max(id) + 1, p_prenom, max(ordre) + 1 from public.famille;

  if p_partenaire is not null then
    insert into public.famille_exclusions (a, b) values (p_prenom, p_partenaire);
  end if;

  -- === ÉTAPE 3 : CHOIX DE Y PARMI CEUX QUI N'ONT PAS ENCORE TIRÉ ===
  select d.* into v_y
  from public.famille d
  where d.jeton is null
    and d.prenom <> p_prenom
    and d.cible is not null
    and not exists (select 1 from public.famille_exclusions e
                    where (e.a = p_prenom and e.b in (d.prenom, d.cible))
                       or (e.b = p_prenom and e.a in (d.prenom, d.cible)))
  order by gen_random_uuid()
  limit 1
  for update;

  if not found then
    raise exception 'AJOUT_IMPOSSIBLE';
  end if;

  -- === ÉTAPE 4 : INSERTION DANS LA CHAÎNE ===
  update public.famille set cible = v_y.cible where prenom = p_prenom;
  update public.famille set cible = p_prenom  where id = v_y.id;
end;
$$;

-- ---------------------------------------------------------------------------
-- Droits d'exécution : tout retirer, puis n'ouvrir que le strict nécessaire.
-- ---------------------------------------------------------------------------

revoke execute on function public.liste_famille()        from public, anon, authenticated;
revoke execute on function public.tirer_famille(text, uuid)      from public, anon, authenticated;
revoke execute on function public.generer_tirage_famille()       from public, anon, authenticated, service_role;
revoke execute on function public.liberer_famille(text)          from public, anon, authenticated, service_role;
revoke execute on function public.ajouter_famille(text, text) from public, anon, authenticated, service_role;

grant execute on function public.liste_famille()   to anon;
grant execute on function public.tirer_famille(text, uuid) to anon;
