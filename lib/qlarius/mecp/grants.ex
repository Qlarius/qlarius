defmodule Qlarius.MeCP.Grants do
  @moduledoc """
  The permission ledger. Every external read is authorized by a grant; this
  module creates, revokes, and checks them.

  `check/3` answers "may this grant be used for this access kind right now?"
  and `budget_status/2` answers "how many disclosures remain this period?"
  (counted from `mecp_access_events`, so the audit trail is the counter).
  """

  import Ecto.Query

  alias Qlarius.Accounts
  alias Qlarius.MeCP.AccessLog
  alias Qlarius.MeCP.Capsules.Scope
  alias Qlarius.MeCP.Grants.Grant
  alias Qlarius.Repo
  alias Qlarius.YouData.Traits.Trait

  def get_grant!(id), do: Repo.get!(Grant, id)

  def create_grant(attrs) do
    %Grant{}
    |> Grant.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Revokes a grant now. Revocation is permanent; issue a new grant to
  re-permit. Pending tag suggestions from the grant are swept in the same
  breath: a revoked counterparty leaves nothing actionable behind.
  """
  def revoke_grant(%Grant{} = grant, now \\ DateTime.utc_now()) do
    with {:ok, revoked} <-
           grant
           |> Ecto.Changeset.change(revoked_at: DateTime.truncate(now, :second))
           |> Repo.update() do
      Qlarius.MeCP.Suggestions.dismiss_all_for_grant(grant.id, now)
      {:ok, revoked}
    end
  end

  def list_grants_for_me_file(me_file_id) do
    Repo.all(
      from g in Grant,
        where: g.me_file_id == ^me_file_id,
        order_by: [desc: g.inserted_at],
        preload: [:mecp_client]
    )
  end

  @doc """
  Grants the given user manages: owned by them (they follow the user's active
  proxy persona) plus legacy grants pinned to the given MeFile snapshot.
  """
  def list_grants_for_owner(user_id, me_file_id) do
    Repo.all(
      from g in Grant,
        join: file in assoc(g, :me_file),
        where: coalesce(g.user_id, file.user_id) == ^user_id,
        where: not is_nil(g.user_id) or g.me_file_id == ^me_file_id,
        order_by: [desc: g.inserted_at],
        preload: [:mecp_client]
    )
  end

  def set_include_very_personal(
        %Accounts.Scope{true_user: %{id: owner_id}},
        grant_id,
        enabled
      )
      when is_integer(owner_id) and is_integer(grant_id) and is_boolean(enabled) do
    Repo.transaction(fn ->
      grant =
        Repo.one(
          from g in Grant,
            join: file in assoc(g, :me_file),
            where: g.id == ^grant_id and coalesce(g.user_id, file.user_id) == ^owner_id,
            lock: fragment("FOR UPDATE OF ?", g)
        )

      case grant && check(grant, :vault) do
        nil -> Repo.rollback(:not_found)
        {:error, reason} -> Repo.rollback(reason)
        :ok when grant.include_very_personal == enabled -> grant
        :ok -> update_sensitivity!(grant, owner_id, enabled)
      end
    end)
  end

  def set_include_very_personal(_, _, _), do: {:error, :not_found}

  defp update_sensitivity!(grant, owner_id, enabled) do
    updated = grant |> Ecto.Changeset.change(include_very_personal: enabled) |> Repo.update!()

    AccessLog.record!(
      updated,
      "sensitivity_change",
      AccessLog.digest({:include_very_personal, grant.id, enabled}),
      %{"actor_user_id" => owner_id, "include_very_personal" => enabled}
    )

    updated
  end

  # A long-lived chat can hold an old grant. Reload its settings for every read.
  def authorize(%Grant{id: id}, kind, now) when is_integer(id) do
    with %Grant{} = current <- Repo.get(Grant, id),
         :ok <- check_access(current, kind, now) do
      scope = Scope.from_grant(current.scope)
      {:ok, current, %{scope | include_very_personal: current.include_very_personal}}
    else
      nil -> {:error, :revoked}
      {:error, _} = error -> error
    end
  end

  def authorize(%Grant{}, _kind, _now), do: {:error, :revoked}

  defp check_access(grant, :suggestion, now), do: check(grant, :vault, now)

  defp check_access(grant, kind, now) do
    with :ok <- check(grant, kind, now), do: check_budget(grant, now)
  end

  @doc "The current grant scope, closed if the grant no longer permits reads."
  def scope(%Grant{} = grant) do
    case authorize(grant, :rerank, DateTime.utc_now()) do
      {:ok, _, scope} -> scope
      {:error, _} -> Scope.new(trait_ids: [])
    end
  end

  def scope(nil), do: Scope.all()

  def allowed_trait_ids(grant_or_scope, ids \\ :all)

  def allowed_trait_ids(%Scope{} = scope, ids) do
    parents =
      from t in Trait,
        where: is_nil(t.parent_trait_id),
        select: map(t, [:id, :parent_trait_id, :trait_category_id, :sensitivity_score])

    query = if ids == :all, do: parents, else: where(parents, [t], t.id in ^ids)

    for trait <- Repo.all(query),
        Scope.allows_trait?(scope, trait),
        into: MapSet.new(),
        do: trait.id
  end

  def allowed_trait_ids(grant, ids), do: allowed_trait_ids(scope(grant), ids)

  @doc """
  Issues (or rotates) the grant-bound MCP bearer token. Returns
  `{:ok, plaintext_token, grant}`; only the SHA-256 hash is stored, so the
  plaintext is shown exactly once.
  """
  def issue_token(%Grant{} = grant) do
    token = "mecp_" <> Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)

    with {:ok, grant} <-
           grant
           |> Ecto.Changeset.change(token_hash: hash_token(token))
           |> Repo.update() do
      {:ok, token, grant}
    end
  end

  @doc "Looks up a grant by its bearer token (client preloaded), or nil."
  def get_grant_by_token(token) when is_binary(token) do
    Repo.one(
      from g in Grant,
        where: g.token_hash == ^hash_token(token),
        preload: [:mecp_client]
    )
  end

  def get_grant_by_token(_), do: nil

  defp hash_token(token) do
    :sha256 |> :crypto.hash(token) |> Base.encode16(case: :lower)
  end

  @doc """
  Whether the grant currently authorizes the given access kind
  (`:rerank | :oracle | :capsule`).

  Returns `:ok` or `{:error, :revoked | :expired | :insufficient_tier}`.
  """
  def check(%Grant{} = grant, kind, now \\ DateTime.utc_now()) do
    required = Grant.required_tier(kind)

    cond do
      not is_nil(grant.revoked_at) ->
        {:error, :revoked}

      not is_nil(grant.expires_at) and DateTime.after?(now, grant.expires_at) ->
        {:error, :expired}

      grant.tier < required ->
        {:error, :insufficient_tier}

      true ->
        :ok
    end
  end

  @doc """
  The grant's disclosure budget standing for the period containing `now`.

  Returns `:unlimited`, `{:remaining, n}`, or `:exhausted`. Disclosures are
  counted from the access log, so the audit trail is the source of truth.
  """
  def budget_status(%Grant{} = grant, now \\ DateTime.utc_now()) do
    case grant.budget do
      budget when budget == %{} ->
        :unlimited

      %{"max" => max} = budget ->
        period = Map.get(budget, "period", "day")
        used = AccessLog.disclosure_count_since(grant.id, period_start(period, now))
        if used >= max, do: :exhausted, else: {:remaining, max - used}
    end
  end

  @doc "Convenience wrapper over `budget_status/2` for gateway guards."
  def check_budget(%Grant{} = grant, now \\ DateTime.utc_now()) do
    case budget_status(grant, now) do
      :exhausted -> {:error, :budget_exhausted}
      _ -> :ok
    end
  end

  @doc "The UTC start of the budget period (`\"day\" | \"week\" | \"month\"`) containing `now`."
  def period_start(period, %DateTime{} = now) do
    date = DateTime.to_date(now)

    start_date =
      case period do
        "day" -> date
        "week" -> Date.beginning_of_week(date)
        "month" -> Date.beginning_of_month(date)
      end

    DateTime.new!(start_date, ~T[00:00:00], "Etc/UTC")
  end
end
