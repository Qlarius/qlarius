defmodule Qlarius.Accounts.SignupIntent do
  @moduledoc false

  alias Qlarius.Qlink.Urls

  @session_key "signup_intent"
  @max_age_seconds 30 * 60
  @auth_prefixes ["/connect", "/login", "/register", "/auth/", "/auto_login/", "/go/signin/"]

  @brand_paths %{
    "youdata" => "/me_file",
    "sponster" => "/ads",
    "tiqit" => "/tiqit/arqade",
    "qlink" => "/qlink/support",
    "qai" => "/text/qai"
  }

  @ads_path "/ads"

  def session_key, do: @session_key

  def routing_enabled? do
    Application.get_env(:qlarius, :task_first_routing, false) == true
  end

  def followup_enabled? do
    Application.get_env(:qlarius, :task_first_followup, false) == true
  end

  def blank(now \\ DateTime.utc_now()) do
    %{
      "id" => Ecto.UUID.generate(),
      "return_to" => nil,
      "brand" => nil,
      "resume" => nil,
      "started_at" => DateTime.to_unix(now)
    }
  end

  def from_session(raw, now \\ DateTime.utc_now())

  def from_session(nil, _now), do: nil

  def from_session(raw, now) when is_map(raw) do
    started = raw["started_at"] || raw[:started_at]

    if is_integer(started) and DateTime.to_unix(now) - started <= @max_age_seconds do
      %{
        "id" => raw["id"] || raw[:id] || Ecto.UUID.generate(),
        "return_to" => sanitize_task(raw["return_to"] || raw[:return_to]),
        "brand" => normalize_brand(raw["brand"] || raw[:brand]),
        "resume" => sanitize_resume(raw["resume"] || raw[:resume]),
        "started_at" => started
      }
    else
      nil
    end
  end

  def from_session(_, _), do: nil

  @doc """
  Current request wins. Params that name a task, brand, or resume replace
  the stored attempt. A request with none of those leaves the stored attempt
  alone. Expired stored attempts are dropped.
  """
  def merge_request(stored, params, now \\ DateTime.utc_now()) when is_map(params) do
    stored = from_session(stored, now)
    incoming = incoming_fields(params)

    cond do
      incoming == %{} and is_nil(stored) ->
        :keep

      incoming == %{} ->
        :keep

      true ->
        base = stored || blank(now)

        {:replace,
         base
         |> Map.merge(incoming)
         |> Map.put("id", Ecto.UUID.generate())
         |> Map.put("started_at", DateTime.to_unix(now))}
    end
  end

  def fill_return_to(intent, path) do
    intent = intent || blank()

    if is_nil(intent["return_to"]) do
      Map.put(intent, "return_to", sanitize_task(path))
    else
      intent
    end
  end

  def destination(intent, opts \\ []) do
    account = Keyword.get(opts, :account, :new)
    ads? = Keyword.get(opts, :ads_available, false) == true
    essentials? = Keyword.get(opts, :essentials_available, false) == true
    essentials = Keyword.get(opts, :essentials_path, "/me_file_builder")

    cond do
      path = task_path(intent) ->
        path

      account == :returning ->
        "/home"

      path = brand_destination(intent, ads?) ->
        path

      ads? ->
        @ads_path

      essentials? ->
        essentials

      true ->
        "/home"
    end
  end

  def action_class(intent, opts \\ []) do
    dest = destination(intent, opts)

    cond do
      task_path(intent) == dest ->
        "task"

      brand_destination(intent, Keyword.get(opts, :ads_available, false) == true) == dest ->
        "brand"

      true ->
        "default"
    end
  end

  def task?(intent), do: is_binary(task_path(intent))

  def same_attempt?(stored, id) when is_map(stored) and is_binary(id) do
    (stored["id"] || stored[:id]) == id
  end

  def same_attempt?(_, _), do: false

  # The guided Builder leads with Essentials. The survey itself opens only from
  # a link that names it.
  def essentials_path(_survey_id), do: "/me_file_builder"

  defp incoming_fields(params) do
    %{}
    |> maybe_put("return_to", sanitize_task(params["return_to"] || params[:return_to]))
    |> maybe_put("brand", normalize_brand(params["utm_brand"] || params[:utm_brand]))
    |> maybe_put("resume", sanitize_resume(params["resume"] || params[:resume]))
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp task_path(nil), do: nil

  defp task_path(intent) do
    case sanitize_task(intent["return_to"]) do
      nil -> nil
      path -> path
    end
  end

  defp brand_destination(nil, _ads?), do: nil

  defp brand_destination(intent, ads?) do
    case Map.get(@brand_paths, intent["brand"]) do
      @ads_path -> if ads?, do: @ads_path, else: nil
      path -> path
    end
  end

  defp sanitize_task(path) do
    case Urls.sanitize_return_to(path) do
      nil ->
        nil

      sanitized ->
        [route | _] = String.split(sanitized, "?", parts: 2)

        if String.contains?(route, "..") or String.contains?(route, "\\") or
             Enum.any?(@auth_prefixes, &String.starts_with?(route, &1)) do
          nil
        else
          sanitized
        end
    end
  end

  defp normalize_brand(brand) when is_binary(brand) do
    down = brand |> String.trim() |> String.downcase()
    if Map.has_key?(@brand_paths, down), do: down, else: nil
  end

  defp normalize_brand(_), do: nil

  defp sanitize_resume(value) when is_binary(value) do
    trimmed = String.trim(value)

    cond do
      trimmed == "" -> nil
      String.length(trimmed) > 80 -> nil
      String.contains?(trimmed, ["/", " ", "?", "&"]) -> nil
      true -> trimmed
    end
  end

  defp sanitize_resume(_), do: nil
end
