defmodule Qlarius.Accounts.Acknowledgements do
  @moduledoc "Append-only records of what a person saw or agreed to, scoped to a MeFile."

  import Ecto.Query

  alias Qlarius.Accounts.UserAcknowledgement
  alias Qlarius.Repo
  alias Qlarius.YouData.Traits.Trait

  # App revision identifiers. Bump the corresponding version when the linked text changes.
  @privacy %{url: "https://qadabra.co/docs/privacy-policy/", version: "1"}
  @terms %{url: "https://qadabra.co/docs/consumer-terms/", version: "1"}
  @notice %{
    version: "1",
    title: "Tag to your comfort level",
    body: [
      "Some tags are everyday, like loving Thai food. Some are more personal, like bunions.",
      "The more you tag, the more relevant your MeFile gets, so add what feels right and skip what doesn't.",
      "Your MeFile pulls relevance in. It never flows out to advertisers. We never sell or share your MeFile. Ever.",
      "Remove any tag, anytime."
    ],
    button: "I understand",
    footer: "Declared, not shared."
  }

  @editor_screens ~w(me_file me_file_builder)

  def privacy_policy, do: @privacy
  def terms, do: @terms
  def notice, do: @notice
  def notice_score, do: 2

  def notice_seen?(me_file_id) do
    Repo.exists?(
      from a in UserAcknowledgement,
        where:
          a.me_file_id == ^me_file_id and a.kind == "sensitivity_notice_seen" and
            a.version == ^@notice.version
    )
  end

  @doc """
  Whether the person accepted the notice while tagging. Signup shows the notice
  to everyone, so reading it there does not count. Tapping it in an editor did
  count before acceptance had a record of its own.
  """
  def accepted?(me_file_id) do
    Repo.exists?(
      from a in UserAcknowledgement,
        where: a.me_file_id == ^me_file_id and a.version == ^@notice.version,
        where:
          a.kind == "personal_tags_accepted" or
            (a.kind == "sensitivity_notice_seen" and a.screen in ^@editor_screens)
    )
  end

  @doc "Personal and Very personal tags open with the notice until it is accepted."
  def notice_required?(me_file_id, parent_trait_id) do
    Repo.exists?(from t in Trait, where: t.id == ^parent_trait_id and t.sensitivity_score > 0) and
      not accepted?(me_file_id)
  end

  def record_acceptance(me_file_id, user_id, screen, metadata \\ %{}) do
    with {:ok, _seen} <- record_notice(me_file_id, user_id, screen, metadata) do
      record("personal_tags_accepted", me_file_id, user_id, screen, metadata)
    end
  end

  def record_notice(me_file_id, user_id, screen, metadata \\ %{}) do
    record("sensitivity_notice_seen", me_file_id, user_id, screen, metadata)
  end

  defp record(kind, me_file_id, user_id, screen, metadata) do
    row = %UserAcknowledgement{
      kind: kind,
      version: @notice.version,
      user_id: user_id,
      me_file_id: me_file_id,
      screen: screen,
      acknowledged_at: metadata[:notice_seen_at] || DateTime.utc_now(),
      ip: known_ip(metadata[:ip]),
      user_agent: metadata[:user_agent]
    }

    # Concurrent tabs and a repeated tap must preserve the first timestamp and screen.
    case Repo.insert(row, on_conflict: :nothing, conflict_target: [:me_file_id, :kind, :version]) do
      {:ok, %{id: nil}} ->
        {:ok,
         Repo.get_by!(UserAcknowledgement,
           me_file_id: me_file_id,
           kind: row.kind,
           version: row.version
         )}

      result ->
        result
    end
  end

  # Signup has no MeFile at tap time. Persist the server-side events together
  # with the new account, never for a pre-existing user or an unchecked box.
  def record_signup(me_file_id, user_id, %{terms_agreed: true, screen: screen} = metadata) do
    terms = %UserAcknowledgement{
      kind: "terms_agreed",
      version: "privacy:#{@privacy.version}/terms:#{@terms.version}",
      privacy_policy_version: @privacy.version,
      terms_version: @terms.version,
      user_id: user_id,
      me_file_id: me_file_id,
      screen: screen,
      acknowledged_at: DateTime.utc_now(),
      ip: known_ip(metadata[:ip]),
      user_agent: metadata[:user_agent]
    }

    with {:ok, row} <- Repo.insert(terms) do
      if metadata[:notice_seen_at] do
        record_notice(me_file_id, user_id, screen, metadata)
      else
        {:ok, row}
      end
    end
  end

  def record_signup(_, _, _), do: {:error, :terms_not_agreed}

  defp known_ip(ip) when is_binary(ip) and ip != "0.0.0.0" and byte_size(ip) <= 45 do
    if match?({:ok, _}, :inet.parse_strict_address(String.to_charlist(ip))), do: ip
  end

  defp known_ip(_), do: nil
end
