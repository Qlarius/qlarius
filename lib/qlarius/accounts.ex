defmodule Qlarius.Accounts do
  @moduledoc """
  The Accounts context.
  """

  import Ecto.Query, warn: false
  alias Qlarius.Repo

  alias Qlarius.Accounts.Acknowledgements
  alias Qlarius.Accounts.{Marketer, Scope, User, UserProxy, UserToken, UserLoginToken}
  alias Qlarius.YouData.MeFiles.MeFile
  alias Qlarius.YouData.Traits.Trait
  alias Qlarius.Wallets.LedgerHeader

  def get_user(id), do: Repo.get(User, id)

  def get_user!(id), do: Repo.get!(User, id)

  def get_user_by_alias(alias) when is_binary(alias) do
    Repo.get_by(User, alias: alias)
  end

  def get_user_by_alias(_), do: nil

  def get_user_with_me_file(id) do
    Repo.get(User, id)
    |> Repo.preload(:me_file)
  end

  def update_user(%User{} = user, attrs) do
    user
    |> User.changeset(attrs)
    |> Repo.update()
  end

  def get_me_file_by_user_id(user_id) do
    from(m in MeFile, where: m.user_id == ^user_id)
    |> Repo.one()
  end

  def alias_available?(alias_value) when is_binary(alias_value) do
    query = from u in User, where: u.alias == ^alias_value

    case Repo.one(query) do
      nil -> true
      _ -> false
    end
  end

  def signup_sensitivity_scores do
    from(t in Trait, where: t.id in [1, 4, 93], select: {t.id, t.sensitivity_score})
    |> Repo.all()
    |> Map.new()
  end

  def register_new_user(attrs, referral_code \\ nil, referral_opts \\ []) do
    Ecto.Multi.new()
    |> Ecto.Multi.insert(:user, User.registration_changeset(%User{}, attrs))
    |> Ecto.Multi.insert(:me_file, fn %{user: user} ->
      referral_code = Qlarius.Referrals.generate_referral_code("mefile")

      proxy? = not is_nil(attrs[:true_user_id])

      MeFile.changeset(
        %MeFile{},
        Map.merge(
          %{
            user_id: user.id,
            date_of_birth: attrs[:date_of_birth],
            display_name: attrs[:alias],
            referral_code: referral_code,
            credit_allowance: Qlarius.Wallets.default_credit_allowance()
          },
          MeFile.default_throttle(proxy?)
        )
      )
    end)
    |> Ecto.Multi.insert(:ledger_header, fn %{me_file: me_file, user: user} ->
      LedgerHeader.changeset(%LedgerHeader{}, %{
        me_file_id: me_file.id,
        description: "Wallet for #{User.mask_alias(user.alias)}",
        balance: Decimal.new("0.00"),
        balance_payable: Decimal.new("0.00")
      })
    end)
    |> maybe_insert_proxy_user(attrs)
    |> maybe_record_signup(attrs)
    |> maybe_insert_me_file_tags(attrs)
    |> maybe_create_referral(referral_code, referral_opts)
    |> Ecto.Multi.run(:enqueue_sync_job, fn _repo, %{me_file: me_file} ->
      Qlarius.Jobs.SyncMeFileToTargetPopulationsWorker.new(%{me_file_id: me_file.id})
      |> Oban.insert()

      {:ok, :enqueued}
    end)
    |> Repo.transaction()
  end

  defp maybe_record_signup(multi, %{signup_acknowledgements: metadata} = attrs) do
    Ecto.Multi.run(multi, :acknowledgements, fn _repo, %{me_file: me_file, user: user} ->
      actor_id = attrs[:true_user_id] || user.id
      Acknowledgements.record_signup(me_file.id, actor_id, metadata)
    end)
  end

  defp maybe_record_signup(multi, _attrs), do: multi

  defp maybe_insert_proxy_user(multi, %{true_user_id: true_user_id})
       when not is_nil(true_user_id) do
    multi
    |> Ecto.Multi.insert(:proxy_user, fn %{user: user} ->
      UserProxy.changeset(%UserProxy{}, %{
        true_user_id: true_user_id,
        proxy_user_id: user.id,
        active: false
      })
    end)
  end

  defp maybe_insert_proxy_user(multi, _attrs), do: multi

  defp maybe_insert_me_file_tags(multi, attrs) do
    multi
    |> Ecto.Multi.run(:me_file_tags, fn _repo, %{user: user, me_file: me_file} ->
      tags = build_me_file_tags(me_file.id, user.id, attrs)
      ids = Enum.map(tags, &Ecto.Changeset.get_field(&1, :trait_id))

      sensitive =
        from child in Trait,
          join: parent in assoc(child, :parent_trait),
          where:
            child.id in ^ids and parent.sensitivity_score == ^Acknowledgements.notice_score() and
              not child.is_skipped_tag

      if ids != [] and Repo.exists?(sensitive) and not Acknowledgements.notice_seen?(me_file.id) do
        {:error, :sensitivity_notice_required}
      else
        {:ok, tags}
      end
    end)
    |> Ecto.Multi.run(:insert_tags, fn repo, %{me_file_tags: tags} ->
      Enum.each(tags, fn tag_changeset ->
        repo.insert!(tag_changeset)
      end)

      {:ok, :inserted}
    end)
  end

  defp maybe_create_referral(multi, nil, _opts), do: multi

  defp maybe_create_referral(multi, referral_code, referral_opts)
       when is_binary(referral_code) do
    require Logger

    Logger.info(
      "🎯 REFERRAL DEBUG - maybe_create_referral called with code: #{inspect(referral_code)}"
    )

    multi
    |> Ecto.Multi.run(:referral, fn _repo, %{me_file: me_file} ->
      Logger.info(
        "🎯 REFERRAL DEBUG - Looking up referrer for code: #{inspect(referral_code)}, me_file_id: #{me_file.id}"
      )

      case Qlarius.Referrals.lookup_referrer_by_code(referral_code) do
        {:ok, referrer_type, referrer_id} ->
          Logger.info(
            "🎯 REFERRAL DEBUG - Found referrer: type=#{referrer_type}, id=#{referrer_id}"
          )

          Qlarius.Referrals.create_referral(
            referrer_type,
            referrer_id,
            me_file.id,
            referral_opts
          )

        {:error, :not_found} ->
          Logger.warning(
            "🎯 REFERRAL DEBUG - No referrer found for code: #{inspect(referral_code)}"
          )

          {:ok, :no_referral}
      end
    end)
  end

  defp build_me_file_tags(me_file_id, user_id, attrs) do
    tags = []

    tags =
      if attrs[:sex_trait_id] do
        sex_trait = Qlarius.YouData.Traits.get_trait!(attrs[:sex_trait_id])

        [
          Qlarius.YouData.MeFiles.MeFileTag.changeset(%Qlarius.YouData.MeFiles.MeFileTag{}, %{
            me_file_id: me_file_id,
            trait_id: attrs[:sex_trait_id],
            tag_value: sex_trait.trait_name,
            added_by: user_id,
            modified_by: user_id
          })
          | tags
        ]
      else
        tags
      end

    tags =
      if attrs[:age_trait_id] do
        age_trait = Qlarius.YouData.Traits.get_trait!(attrs[:age_trait_id])

        [
          Qlarius.YouData.MeFiles.MeFileTag.changeset(%Qlarius.YouData.MeFiles.MeFileTag{}, %{
            me_file_id: me_file_id,
            trait_id: attrs[:age_trait_id],
            tag_value: age_trait.trait_name,
            added_by: user_id,
            modified_by: user_id
          })
          | tags
        ]
      else
        tags
      end

    tags =
      if attrs[:zip_code_trait_id] && attrs[:home_zip] do
        [
          Qlarius.YouData.MeFiles.MeFileTag.changeset(%Qlarius.YouData.MeFiles.MeFileTag{}, %{
            me_file_id: me_file_id,
            trait_id: attrs[:zip_code_trait_id],
            tag_value: attrs[:home_zip],
            added_by: user_id,
            modified_by: user_id
          })
          | tags
        ]
      else
        tags
      end

    tags
  end

  def create_proxy_user(true_user_id, proxy_user_id) do
    %UserProxy{}
    |> UserProxy.changeset(%{
      true_user_id: true_user_id,
      proxy_user_id: proxy_user_id,
      active: false
    })
    |> Repo.insert()
  end

  def activate_proxy_user(true_user_id, proxy_user_id) do
    Repo.transaction(fn ->
      from(up in UserProxy, where: up.true_user_id == ^true_user_id)
      |> Repo.update_all(set: [active: false])

      from(up in UserProxy,
        where: up.true_user_id == ^true_user_id and up.proxy_user_id == ^proxy_user_id
      )
      |> Repo.update_all(set: [active: true])
    end)
  end

  @doc """
  Subscribes to scoped notifications about any marketer changes.
  """
  def subscribe_marketer(%Scope{} = _scope) do
    raise "TODO"
  end

  @doc """
  Returns the list of marketers.

  ## Examples

      iex> list_marketers(scope)
      [%Marketer{}, ...]

  """
  def list_marketers(%Scope{} = _scope) do
    raise "TODO"
  end

  @doc """
  Gets a single marketer.

  Raises if the Marketer does not exist.

  ## Examples

      iex> get_marketer!(scope, 123)
      %Marketer{}

  """
  # id parameter not used in TODO stub function
  @spec get_marketer!(term(), term()) :: no_return()
  def get_marketer!(%Scope{} = _scope, _id), do: raise("TODO")

  @doc """
  Creates a marketer.

  ## Examples

      iex> create_marketer(scope, %{field: value})
      {:ok, %Marketer{}}

      iex> create_marketer(scope, %{field: bad_value})
      {:error, ...}

  """
  # attrs parameter not used in TODO stub function
  @spec create_marketer(term()) :: no_return()
  def create_marketer(scope), do: create_marketer(scope, %{})

  @spec create_marketer(term(), map()) :: no_return()
  def create_marketer(%Scope{} = _scope, _attrs) do
    raise "TODO"
  end

  @doc """
  Updates a marketer.

  ## Examples

      iex> update_marketer(scope, marketer, %{field: new_value})
      {:ok, %Marketer{}}

      iex> update_marketer(scope, marketer, %{field: bad_value})
      {:error, ...}

  """
  # marketer and attrs parameters not used in TODO stub function
  @spec update_marketer(term(), term(), map()) :: no_return()
  def update_marketer(%Scope{} = _scope, %Marketer{} = _marketer, _attrs) do
    raise "TODO"
  end

  @doc """
  Deletes a Marketer.

  ## Examples

      iex> delete_marketer(scope, marketer)
      {:ok, %Marketer{}}

      iex> delete_marketer(scope, marketer)
      {:error, ...}

  """
  # marketer parameter not used in TODO stub function
  @spec delete_marketer(term(), term()) :: no_return()
  def delete_marketer(%Scope{} = _scope, %Marketer{} = _marketer) do
    raise "TODO"
  end

  @doc """
  Returns a data structure for tracking marketer changes.

  ## Examples

      iex> change_marketer(scope, marketer)
      %Todo{...}

  """
  # marketer parameter not used in TODO stub function
  @spec change_marketer(term(), term()) :: no_return()
  def change_marketer(scope, marketer), do: change_marketer(scope, marketer, %{})

  @spec change_marketer(term(), term(), map()) :: no_return()
  def change_marketer(%Scope{} = _scope, %Marketer{} = _marketer, _attrs) do
    raise "TODO"
  end

  def get_user_by_phone_number(phone_number) do
    formatted_phone = format_phone_for_lookup(phone_number)
    hash = hash_phone_number(formatted_phone)
    Repo.get_by(User, mobile_number_hash: hash)
  end

  defp format_phone_for_lookup(phone) when is_binary(phone) do
    cond do
      String.starts_with?(phone, "+1") -> phone
      String.starts_with?(phone, "1") -> "+#{phone}"
      true -> "+1#{phone}"
    end
  end

  defp hash_phone_number(phone) do
    :crypto.hash(:sha256, phone)
  end

  def generate_user_session_token(user) do
    {token, user_token} = UserToken.build_session_token(user)
    Repo.insert!(user_token)
    token
  end

  def generate_user_remember_me_token(user) do
    {token, user_token} = UserToken.build_remember_me_token(user)
    Repo.insert!(user_token)
    token
  end

  def get_user_by_session_token(token) do
    {:ok, query} = UserToken.verify_session_token_query(token)
    Repo.one(query) |> Repo.preload(me_file: :ledger_header)
  end

  def get_user_by_remember_me_token(token) do
    {:ok, query} = UserToken.verify_remember_me_token_query(token)
    Repo.one(query) |> Repo.preload(me_file: :ledger_header)
  end

  def delete_user_session_token(token) do
    Repo.delete_all(UserToken.by_token_and_context_query(token, "session"))
    :ok
  end

  def delete_all_user_tokens(user) do
    Repo.delete_all(UserToken.by_user_and_contexts_query(user, :all))
  end

  def update_user_sign_in_tracking(user, attrs) do
    user
    |> Ecto.Changeset.change(attrs)
    |> Repo.update()
  end

  def generate_user_login_token(user_id) do
    login_token = UserLoginToken.build_login_token(user_id)
    Repo.insert!(login_token)
    login_token.token
  end

  def get_user_by_login_token(token) do
    query = UserLoginToken.verify_token_query(token)

    case Repo.one(query) do
      nil ->
        nil

      login_token ->
        login_token
        |> Ecto.Changeset.change(%{used: true})
        |> Repo.update!()

        get_user!(login_token.user_id)
    end
  end

  @doc """
  Generates a short-lived (10 min), single-use sign-in token for on-demand Qai
  Messages handoffs. `return_to` is sanitized to a local path.
  """
  def generate_qai_signin_token(%User{} = user, return_to \\ "/home") do
    safe_return_to = Qlarius.Qlink.Urls.sanitize_return_to(return_to) || "/home"
    {url_token, user_token} = UserToken.build_qai_signin_token(user, safe_return_to)
    Repo.insert!(user_token)
    url_token
  end

  @doc """
  Non-destructively inspects a Qai sign-in token for `GET` rendering so link
  previewers and browser prefetches never consume the token.
  """
  def peek_qai_signin_token(url_token) when is_binary(url_token) and url_token != "" do
    query =
      from t in UserToken.verify_qai_signin_token_query(url_token),
        select: %{user_id: t.user_id, return_to: t.sent_to}

    case Repo.one(query) do
      %{user_id: user_id, return_to: return_to} ->
        {:ok,
         %{
           user_id: user_id,
           return_to: Qlarius.Qlink.Urls.sanitize_return_to(return_to) || "/home"
         }}

      nil ->
        :error
    end
  end

  def peek_qai_signin_token(_), do: :error

  @doc """
  Atomically consumes a valid Qai sign-in token on `POST` confirmation.
  Returns `{:ok, user, return_to}` or `:error`.
  """
  def consume_qai_signin_token(url_token) when is_binary(url_token) and url_token != "" do
    query =
      from t in UserToken.verify_qai_signin_token_query(url_token),
        select: {t.user_id, t.sent_to}

    case Repo.delete_all(query) do
      {1, [{user_id, return_to}]} ->
        case Repo.get(User, user_id) do
          %User{} = user ->
            {:ok, user, Qlarius.Qlink.Urls.sanitize_return_to(return_to) || "/home"}

          nil ->
            :error
        end

      _ ->
        :error
    end
  end

  def consume_qai_signin_token(_), do: :error

  @doc "Deletes expired Qai sign-in tokens."
  def prune_expired_qai_signin_tokens do
    {deleted, _} = Repo.delete_all(UserToken.expired_qai_signin_tokens_query())
    deleted
  end

  @doc """
  Account-deletion safety net. Nilifies any leftover `me_file_id`,
  `matching_tags_snapshot`, and `session_id` on engagement events.
  New engagement writes no longer store those fields; keep this until
  the columns are dropped in a later change.

  There is no `delete_user/1` yet; call this from that path when it lands.
  """
  def anonymize_user_personal_data(%User{} = user) do
    user = Repo.preload(user, :me_file)

    if user.me_file do
      Qlarius.Tiqit.ContentEngagement.anonymize_for_me_file(user.me_file.id)
    else
      {0, nil}
    end
  end
end
