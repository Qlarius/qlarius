defmodule QlariusWeb.Api.Admin.TiqitClassController do
  use QlariusWeb, :controller

  alias Qlarius.AdminApi.TiqitClasses
  alias QlariusWeb.Api.Admin.Responder

  def index(conn, params) do
    case TiqitClasses.list(params) do
      {:ok, classes} ->
        json(conn, %{count: length(classes), tiqit_classes: Enum.map(classes, &class_json/1)})

      {:error, reason} ->
        Responder.error(conn, reason)
    end
  end

  def create(conn, params) do
    case TiqitClasses.create(params, write_opts(conn, params)) do
      {:ok, %{dry_run: false, records: [%{action: "create"}]} = result} ->
        conn |> put_status(201) |> json(result)

      {:ok, result} ->
        json(conn, result)

      {:error, reason} ->
        Responder.error(conn, reason)
    end
  end

  def update(conn, %{"id" => id} = params) do
    write(conn, TiqitClasses.update(id, params, write_opts(conn, params)))
  end

  def delete(conn, %{"id" => id} = params) do
    write(conn, TiqitClasses.delete(id, write_opts(conn, params)))
  end

  def bulk(conn, params) do
    write(conn, TiqitClasses.bulk(params, write_opts(conn, params)))
  end

  defp write(conn, {:ok, result}), do: json(conn, result)
  defp write(conn, {:error, reason}), do: Responder.error(conn, reason)

  defp write_opts(conn, params) do
    [
      dry_run: Responder.dry_run?(params),
      actor: %{
        user_id: conn.assigns.current_scope.true_user.id,
        token: conn.assigns[:admin_api_token_label] || "session"
      }
    ]
  end

  defp class_json(class) do
    %{
      id: class.id,
      catalog_id: class.catalog_id,
      content_group_id: class.content_group_id,
      content_piece_id: class.content_piece_id,
      duration_hours: class.duration_hours,
      price: class.price,
      active: class.active
    }
  end
end
