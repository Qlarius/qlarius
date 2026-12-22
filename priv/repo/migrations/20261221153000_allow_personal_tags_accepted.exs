defmodule Qlarius.Repo.Migrations.AllowPersonalTagsAccepted do
  use Ecto.Migration

  def up do
    replace_constraint("kind IN ('sensitivity_notice_seen', 'personal_tags_accepted')", true)
  end

  # Rows can't be deleted, so rolling back must tolerate the ones already saved.
  def down, do: replace_constraint("kind = 'sensitivity_notice_seen'", false)

  defp replace_constraint(notice_kinds, validate) do
    drop constraint(:user_acknowledgements, :acknowledgement_versions)

    create constraint(:user_acknowledgements, :acknowledgement_versions,
             check: """
             (kind = 'terms_agreed' AND privacy_policy_version IS NOT NULL AND terms_version IS NOT NULL)
             OR (#{notice_kinds} AND privacy_policy_version IS NULL AND terms_version IS NULL)
             """,
             validate: validate
           )
  end
end
