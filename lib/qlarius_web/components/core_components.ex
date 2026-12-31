defmodule QlariusWeb.CoreComponents do
  @moduledoc """
  Provides core UI components.

  At first glance, this module may seem daunting, but its goal is to provide
  core building blocks for your application, such as tables, forms, and
  inputs. The components consist mostly of markup and are well-documented
  with doc strings and declarative assigns. You may customize and style
  them in any way you want, based on your application growth and needs.

  The foundation for styling is Tailwind CSS, a utility-first CSS framework,
  augmented with daisyUI, a Tailwind CSS plugin that provides UI components
  and themes. Here are useful references:

    * [daisyUI](https://daisyui.com/docs/intro/) - a good place to get
      started and see the available components.

    * [Tailwind CSS](https://tailwindcss.com) - the foundational framework
      we build on. You will use it for layout, sizing, flexbox, grid, and
      spacing.

    * [Heroicons](https://heroicons.com) - see `icon/1` for usage.

    * [Phoenix.Component](https://hexdocs.pm/phoenix_live_view/Phoenix.Component.html) -
      the component system used by Phoenix. Some components, such as `<.link>`
      and `<.form>`, are defined there.

  """
  use QlariusWeb, :verified_routes
  use Phoenix.Component
  use Gettext, backend: QlariusWeb.Gettext

  alias Phoenix.LiveView.JS

  @doc """
  Renders a flash notice: a pill at the top centre of the screen with a
  primary border. It drops in from above with a small shimmy, then rises back
  out after a few seconds (or when tapped) and clears itself (FlashAutoHide).
  Pass `auto_hide={false}` for notices that stay until something else hides
  them (the connection notices in `flash_group/1`).

  ## Examples

      <.flash kind={:info} flash={@flash} />
      <.flash kind={:info} phx-mounted={show("#flash")}>Welcome Back!</.flash>
  """
  attr :id, :string, doc: "the optional id of flash container"
  attr :flash, :map, default: %{}, doc: "the map of flash messages to display"
  attr :title, :string, default: nil
  attr :kind, :atom, values: [:info, :error], doc: "used for styling and flash lookup"
  attr :auto_hide, :boolean, default: true, doc: "rise out and clear after a few seconds"
  attr :icon, :string, default: nil, doc: "icon in the circle (defaults by kind)"
  attr :icon_class, :string, default: nil
  attr :is_pwa, :boolean, default: false, doc: "whether running as PWA"
  attr :is_mobile, :boolean, default: false, doc: "whether on mobile device"
  attr :rest, :global, doc: "the arbitrary HTML attributes to add to the flash container"

  slot :inner_block, doc: "the optional inner block that renders the flash message"

  def flash(assigns) do
    assigns = assign_new(assigns, :id, fn -> "flash-#{assigns.kind}" end)

    ~H"""
    <div
      :if={msg = render_slot(@inner_block) || Phoenix.Flash.get(@flash, @kind)}
      id={@id}
      phx-hook="FlashAutoHide"
      data-kind={@kind}
      data-auto-hide={to_string(@auto_hide)}
      phx-click={
        !@auto_hide && JS.push("lv:clear-flash", value: %{key: @kind}) |> JS.hide(to: "##{@id}")
      }
      role={if @kind == :error, do: "alert", else: "status"}
      class={["flash-pill", "flash-pill--#{@kind}"]}
      {@rest}
    >
      <span class="flash-pill__icon" aria-hidden="true">
        <.icon
          name={@icon || if(@kind == :error, do: "hero-exclamation-triangle", else: "hero-check")}
          class={"size-4 #{@icon_class}"}
        />
      </span>
      <div class="min-w-0">
        <p :if={@title} class="flash-pill__title">{@title}</p>
        <p class="flash-pill__msg">{msg}</p>
      </div>
      <button type="button" class="flash-pill__close" aria-label={gettext("close")}>
        <.icon name="hero-x-mark" class="size-4" />
      </button>
    </div>
    """
  end

  @doc """
  Renders a button with navigation support.

  ## Examples

      <.button>Send!</.button>
      <.button phx-click="go" variant="primary">Send!</.button>
      <.button navigate={~p"/"}>Home</.button>
  """
  attr :rest, :global, include: ~w(href navigate patch method download name value disabled type)
  attr :class, :string
  attr :variant, :string, values: ~w(primary outline)
  slot :inner_block, required: true

  def button(%{rest: rest} = assigns) do
    variants = %{
      "primary" => "btn-primary",
      "outline" => "btn-outline",
      nil => "btn-primary btn-soft"
    }

    class = Map.fetch!(variants, assigns[:variant]) <> " " <> (assigns[:rest][:class] || "")
    assigns = assign(assigns, :class, class)

    if rest[:href] || rest[:navigate] || rest[:patch] do
      ~H"""
      <.link class={["btn", @class]} {@rest}>
        {render_slot(@inner_block)}
      </.link>
      """
    else
      ~H"""
      <button class={["btn", @class]} {@rest}>
        {render_slot(@inner_block)}
      </button>
      """
    end
  end

  @doc """
  Joined pill selector track for filter/tab toggles (/ads, /tiqits, me_file, etc.).

  Wrap `<.pill_join_item>` buttons inside. Set `size` to scale every item
  (`compact`, `default`, or `large`; default is `default`).
  """
  attr :class, :any, default: nil
  attr :label, :string, required: true
  attr :size, :string, default: "default", values: ~w(compact default large)
  attr :rest, :global, include: ~w(id tabindex phx-mounted)
  slot :inner_block, required: true

  def pill_join_selector(assigns) do
    ~H"""
    <div
      class={[
        "join pill-join-selector pill-join-selector--#{@size} [--radius-field:9999px]",
        @class
      ]}
      role="group"
      aria-label={@label}
      {@rest}
    >
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :active, :boolean, default: false
  attr :size, :string, values: ~w(compact default large)
  attr :class, :any, default: nil

  attr :rest, :global,
    include:
      ~w(phx-click phx-target phx-value-type phx-value-status phx-value-expanded phx-value-mode disabled aria-pressed aria-label)

  slot :inner_block, required: true

  def pill_join_item(assigns) do
    assigns = assign_new(assigns, :size, fn -> nil end)

    ~H"""
    <button
      type="button"
      class={[
        "join-item btn whitespace-nowrap",
        pill_join_item_size_class(@size),
        @active && "btn-active",
        @class
      ]}
      {@rest}
    >
      {render_slot(@inner_block)}
    </button>
    """
  end

  defp pill_join_item_size_class(nil), do: nil
  defp pill_join_item_size_class("compact"), do: "btn-sm"
  defp pill_join_item_size_class("default"), do: "btn-md"
  defp pill_join_item_size_class("large"), do: "btn-lg"

  @doc """
  Renders a simple form.

  ## Examples

      <.simple_form for={@form} phx-change="validate" phx-submit="save">
        <.input field={@form[:email]} type="email" />
        <.button>Save</.button>
      </.simple_form>
  """
  attr :for, :any, required: true, doc: "the datastructure for the form"
  attr :as, :any, default: nil, doc: "the server side parameter to collect all input under"

  attr :multipart, :boolean,
    default: false,
    doc: "sets enctype to multipart/form-data for file uploads"

  attr :rest, :global, include: ~w(autocomplete name rel action enctype method novalidate target)

  slot :inner_block, required: true
  slot :actions, doc: "the slot for form actions"

  def simple_form(assigns) do
    ~H"""
    <.form :let={f} for={@for} as={@as} enctype={(@multipart && "multipart/form-data") || nil} {@rest}>
      <div class="space-y-2">
        {render_slot(@inner_block, f)}
        <div :for={action <- @actions} class="mt-2 flex items-center justify-between gap-6">
          {render_slot(action, f)}
        </div>
      </div>
    </.form>
    """
  end

  @doc """
  Renders an input with label and error messages.

  A `Phoenix.HTML.FormField` may be passed as argument,
  which is used to retrieve the input name, id, and values.
  Otherwise all attributes may be passed explicitly.

  ## Types

  This function accepts all HTML input types, considering that:

    * You may also set `type="select"` to render a `<select>` tag

    * `type="checkbox"` is used exclusively to render boolean values

    * For live file uploads, see `Phoenix.Component.live_file_input/1`

  See https://developer.mozilla.org/en-US/docs/Web/HTML/Element/input
  for more information. Unsupported types, such as hidden and radio,
  are best written directly in your templates.

  ## Examples

      <.input field={@form[:email]} type="email" />
      <.input name="my-input" errors={["oh no!"]} />
  """
  attr :id, :any, default: nil
  attr :name, :any
  attr :label, :string, default: nil
  attr :value, :any

  attr :type, :string,
    default: "text",
    values: ~w(checkbox color date datetime-local email file month number password
               search select tel text textarea time url week)

  attr :field, Phoenix.HTML.FormField,
    doc: "a form field struct retrieved from the form, for example: @form[:email]"

  attr :errors, :list, default: []
  attr :checked, :boolean, doc: "the checked flag for checkbox inputs"
  attr :prompt, :string, default: nil, doc: "the prompt for select inputs"
  attr :description, :string, default: nil
  attr :options, :list, doc: "the options to pass to Phoenix.HTML.Form.options_for_select/2"
  attr :multiple, :boolean, default: false, doc: "the multiple flag for select inputs"
  attr :class, :string, default: nil, doc: "the input class to use over defaults"
  attr :error_class, :string, default: nil, doc: "the input error class to use over defaults"

  attr :rest, :global,
    include: ~w(accept autocomplete capture cols disabled form list max maxlength min minlength
                multiple pattern placeholder readonly required rows size step)

  def input(%{field: %Phoenix.HTML.FormField{} = field} = assigns) do
    errors = if Phoenix.Component.used_input?(field), do: field.errors, else: []

    assigns
    |> assign(field: nil, id: assigns.id || field.id)
    |> assign(:errors, Enum.map(errors, &translate_error(&1)))
    |> assign_new(:name, fn -> if assigns.multiple, do: field.name <> "[]", else: field.name end)
    |> assign_new(:value, fn -> field.value end)
    |> input()
  end

  def input(%{type: "checkbox"} = assigns) do
    assigns =
      assign_new(assigns, :checked, fn ->
        Phoenix.HTML.Form.normalize_value("checkbox", assigns[:value])
      end)

    ~H"""
    <fieldset class="fieldset mb-2">
      <label>
        <input type="hidden" name={@name} value="false" disabled={@rest[:disabled]} />
        <span class="fieldset-label">
          <input
            type="checkbox"
            id={@id}
            name={@name}
            value="true"
            checked={@checked}
            class="checkbox checkbox-sm"
            {@rest}
          />{@label}
        </span>
      </label>
      <.error :for={msg <- @errors}>{msg}</.error>
    </fieldset>
    """
  end

  def input(%{type: "select"} = assigns) do
    ~H"""
    <fieldset class="fieldset mb-2">
      <label>
        <span :if={@label} class="fieldset-label mb-1">{@label}</span>
        <select
          id={@id}
          name={@name}
          class={["w-full select", @errors != [] && (@error_class || "select-error")]}
          multiple={@multiple}
          {@rest}
        >
          <option :if={@prompt} value="">{@prompt}</option>
          {Phoenix.HTML.Form.options_for_select(@options, @value)}
        </select>
      </label>
      <.error :for={msg <- @errors}>{msg}</.error>
    </fieldset>
    """
  end

  def input(%{type: "textarea"} = assigns) do
    ~H"""
    <fieldset class="fieldset mb-2">
      <label>
        <span :if={@label} class="fieldset-label mb-1">{@label}</span>
        <textarea
          id={@id}
          name={@name}
          class={[
            "w-full textarea",
            @errors != [] && (@error_class || "textarea-error")
          ]}
          {@rest}
        >{Phoenix.HTML.Form.normalize_value("textarea", @value)}</textarea>
      </label>
      <.error :for={msg <- @errors}>{msg}</.error>
    </fieldset>
    """
  end

  # All other inputs text, datetime-local, url, password, etc. are handled here...
  def input(assigns) do
    assigns = assign(assigns, :class, ["w-full input input-bordered", assigns.rest[:class] || ""])

    ~H"""
    <fieldset class="fieldset mb-2">
      <label>
        <span :if={@label} class="fieldset-label mb-1">{@label}</span>
        <input
          type={@type}
          name={@name}
          id={@id}
          value={Phoenix.HTML.Form.normalize_value(@type, @value)}
          class={@class}
          {@rest}
        />
      </label>
      <p :if={@description} class="fieldset-description mt-1">{@description}</p>
      <.error :for={msg <- @errors}>{msg}</.error>
    </fieldset>
    """
  end

  # Helper used by inputs to generate form errors
  # made public so it can be used in the existing (pre-1.8)
  # auth pages
  def error(assigns) do
    ~H"""
    <p class="mt-1.5 flex gap-2 items-center text-sm text-error">
      <.icon name="hero-exclamation-circle" class="size-5" />
      {render_slot(@inner_block)}
    </p>
    """
  end

  @doc """
  Renders a header with title.
  """
  attr :class, :string, default: nil

  slot :inner_block, required: true
  slot :subtitle
  slot :actions

  def header(assigns) do
    ~H"""
    <header class={[@actions != [] && "flex items-center justify-between gap-6", "pb-6", @class]}>
      <div>
        <h1 class="text-xl font-bold text-base-content leading-8">
          {render_slot(@inner_block)}
        </h1>
        <p :if={@subtitle != []} class="text-sm text-base-content/60 mt-1">
          {render_slot(@subtitle)}
        </p>
      </div>
      <div class="flex-none">{render_slot(@actions)}</div>
    </header>
    """
  end

  @doc """
  Renders a table with generic styling.

  ## Examples

      <.table id="users" rows={@users}>
        <:col :let={user} label="id">{user.id}</:col>
        <:col :let={user} label="alias">{user.alias}</:col>
      </.table>
  """
  attr :id, :string, required: true
  attr :rows, :list, required: true
  attr :row_id, :any, default: nil, doc: "the function for generating the row id"
  attr :row_click, :any, default: nil, doc: "the function for handling phx-click on each row"
  attr :row_class, :any, default: nil, doc: "the function for generating additional row classes"
  attr :zebra, :boolean, default: true

  attr :row_item, :any,
    default: &Function.identity/1,
    doc: "the function for mapping each row before calling the :col and :action slots"

  slot :col, required: true do
    attr :label, :string
  end

  slot :action, doc: "the slot for showing user actions in the last table column"

  def table(assigns) do
    assigns =
      with %{rows: %Phoenix.LiveView.LiveStream{}} <- assigns do
        assign(assigns, row_id: assigns.row_id || fn {id, _item} -> id end)
      end

    ~H"""
    <table class={["table", @zebra && "table-zebra"]}>
      <thead>
        <tr>
          <th :for={col <- @col}>{col[:label]}</th>
          <th :if={@action != []}>
            <span class="sr-only">{gettext("Actions")}</span>
          </th>
        </tr>
      </thead>
      <tbody id={@id} phx-update={is_struct(@rows, Phoenix.LiveView.LiveStream) && "stream"}>
        <tr :for={row <- @rows} id={@row_id && @row_id.(row)} class={@row_class && @row_class.(row)}>
          <td
            :for={col <- @col}
            phx-click={@row_click && @row_click.(row)}
            class={@row_click && "hover:cursor-pointer"}
          >
            {render_slot(col, @row_item.(row))}
          </td>
          <td :if={@action != []} class="w-0 font-semibold">
            <div class="flex gap-4">
              <%= for action <- @action do %>
                {render_slot(action, @row_item.(row))}
              <% end %>
            </div>
          </td>
        </tr>
      </tbody>
    </table>
    """
  end

  @doc """
  Renders a data list.

  ## Examples

      <.list>
        <:item title="Title">{@post.title}</:item>
        <:item title="Views">{@post.views}</:item>
      </.list>
  """
  slot :item, required: true do
    attr :title, :string, required: true
  end

  def list(assigns) do
    ~H"""
    <ul class="list">
      <li :for={item <- @item} class="list-row">
        <div class="list-col-grow">
          <div class="font-bold">{item.title}</div>
          <div>{render_slot(item)}</div>
        </div>
      </li>
    </ul>
    """
  end

  @doc """
  Renders a [Heroicon](https://heroicons.com).

  Heroicons come in three styles – outline, solid, and mini.
  By default, the outline style is used, but solid and mini may
  be applied by using the `-solid` and `-mini` suffix.

  You can customize the size and colors of the icons by setting
  width, height, and background color classes.

  Icons are extracted from the `deps/heroicons` directory and bundled within
  your compiled app.css by the plugin in `assets/vendor/heroicons.js`.

  ## Examples

      <.icon name="hero-x-mark" />
      <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
  """
  attr :name, :string, required: true
  attr :class, :string, default: "size-4"

  def icon(%{name: "hero-" <> _} = assigns) do
    ~H"""
    <span class={[@name, @class]} />
    """
  end

  ## JS Commands

  def show(js \\ %JS{}, selector) do
    JS.show(js,
      to: selector,
      time: 300,
      transition:
        {"transition-all ease-out duration-300",
         "opacity-0 translate-y-4 sm:translate-y-0 sm:scale-95",
         "opacity-100 translate-y-0 sm:scale-100"}
    )
  end

  def hide(js \\ %JS{}, selector) do
    JS.hide(js,
      to: selector,
      time: 200,
      transition:
        {"transition-all ease-in duration-200", "opacity-100 translate-y-0 sm:scale-100",
         "opacity-0 translate-y-4 sm:translate-y-0 sm:scale-95"}
    )
  end

  @doc """
  Translates an error message using gettext.
  """
  def translate_error({msg, opts}) do
    # When using gettext, we typically pass the strings we want
    # to translate as a static argument:
    #
    #     # Translate the number of files with plural rules
    #     dngettext("errors", "1 file", "%{count} files", count)
    #
    # However the error messages in our forms and APIs are generated
    # dynamically, so we need to translate them by calling Gettext
    # with our gettext backend as first argument. Translations are
    # available in the errors.po file (as we use the "errors" domain).
    if count = opts[:count] do
      Gettext.dngettext(QlariusWeb.Gettext, "errors", msg, msg, count, opts)
    else
      Gettext.dgettext(QlariusWeb.Gettext, "errors", msg, opts)
    end
  end

  @doc """
  Translates the errors for a field from a keyword list of errors.
  """
  def translate_errors(errors, field) when is_list(errors) do
    for {^field, {msg, opts}} <- errors, do: translate_error({msg, opts})
  end

  @doc """
  Renders a back navigation link.

  ## Examples

      <.back navigate={~p"/posts"}>Back to posts</.back>
  """
  attr :navigate, :any, required: true
  slot :inner_block, required: true

  def back(assigns) do
    ~H"""
    <div class="mt-2">
      <.link
        navigate={@navigate}
        class="text-sm font-semibold leading-6 text-base-content hover:text-primary inline-flex items-center gap-2"
      >
        <.icon name="hero-arrow-left" class="h-4 w-4" />
        {render_slot(@inner_block)}
      </.link>
    </div>
    """
  end

  attr :class, :string, default: nil
  attr :href, :string, required: true
  attr :method, :string, default: nil
  attr :rest, :global

  slot :inner_block, required: true

  def a(assigns) do
    ~H"""
    <.link
      class={["text-sm text-primary hover:text-primary-focus", @class]}
      href={@href}
      method={@method}
      {@rest}
    >
      {render_slot(@inner_block)}
    </.link>
    """
  end

  @doc """
  Popover hierarchy navigator — round chevron-up button opens ancestors back to root.

  `crumbs` is a list of `{label, path}` pairs; `current` is the active page (non-link).
  """
  attr :id, :string, default: nil
  attr :root_label, :string, required: true
  attr :root_path, :string, required: true
  attr :root_icon, :string, default: nil
  attr :crumbs, :list, default: []
  attr :current, :string, default: nil
  attr :title, :string, default: nil
  attr :title_class, :string, default: "text-2xl font-bold text-base-content truncate min-w-0"
  attr :class, :string, default: nil
  attr :size, :atom, default: :sm, values: [:xs, :sm]

  def hierarchy_nav_popover(assigns) do
    popover_id =
      assigns.id ||
        hierarchy_nav_id(assigns.root_path, assigns.crumbs, assigns.current)

    button_class =
      case assigns.size do
        :xs -> "btn-circle btn-ghost btn-xs h-7 w-7 min-h-7 min-w-7"
        :sm -> "btn-circle btn-ghost btn-sm h-8 w-8 min-h-8 min-w-8"
      end

    icon_class = if assigns.size == :xs, do: "h-3.5 w-3.5", else: "h-4 w-4"

    assigns =
      assigns
      |> assign(:popover_id, popover_id)
      |> assign(:button_class, button_class)
      |> assign(:icon_class, icon_class)

    wrapper_class =
      if assigns.title,
        do: ["flex items-center gap-2 min-w-0", assigns.class],
        else: ["shrink-0 mb-1", assigns.class]

    assigns = assign(assigns, :wrapper_class, wrapper_class)

    ~H"""
    <div class={@wrapper_class}>
      <h1 :if={@title} class={@title_class}>{@title}</h1>
      <.popover
        id={@popover_id}
        placement="top"
        position_strategy="fixed"
        trigger_type="click"
        use_floating_size={false}
        root_class="inline-block shrink-0"
        class="w-max min-w-[11rem] max-w-[min(20rem,calc(100vw-1.5rem))] px-1 py-1.5 shadow-lg"
      >
        <:trigger>
          <button
            type="button"
            class={[
              @button_class,
              "cursor-pointer border border-base-content/10 text-base-content/50",
              "hover:text-base-content hover:border-base-content/20 hover:bg-base-200/80"
            ]}
            aria-label={"Navigate up from #{@current || @title || hierarchy_nav_leaf_label(@crumbs, @root_label)}"}
          >
            <.icon name="hero-chevron-up" class={@icon_class} />
          </button>
        </:trigger>
        <:content>
          <nav aria-label="Page hierarchy">
            <ul class="menu menu-sm p-0 gap-0 w-full">
              <li class="min-w-0">
                <.link
                  navigate={@root_path}
                  class="rounded-md text-base-content/80 hover:text-base-content truncate"
                  phx-click={JS.dispatch("qlarius:close-popover", detail: %{id: @popover_id})}
                >
                  <.icon :if={@root_icon} name={@root_icon} class="h-4 w-4 shrink-0 opacity-70" />
                  <span class="truncate">{@root_label}</span>
                </.link>
              </li>
              <li :for={{label, path} <- @crumbs} class="min-w-0">
                <.link
                  navigate={path}
                  class="rounded-md text-base-content/80 hover:text-base-content truncate"
                  phx-click={JS.dispatch("qlarius:close-popover", detail: %{id: @popover_id})}
                >
                  <span class="truncate">{label}</span>
                </.link>
              </li>
              <li :if={@current} class="min-w-0">
                <span class="rounded-md font-semibold text-base-content truncate pointer-events-none">
                  {@current}
                </span>
              </li>
            </ul>
          </nav>
        </:content>
      </.popover>
    </div>
    """
  end

  defp hierarchy_nav_id(root_path, crumbs, current) do
    ([root_path | Enum.map(crumbs, &elem(&1, 1))] ++ [current || ""])
    |> Enum.join("-")
    |> then(&("hierarchy-nav-" <> &1))
    |> String.replace(~r/[^a-zA-Z0-9_-]/, "-")
  end

  defp hierarchy_nav_leaf_label(crumbs, root_label) do
    case List.last(crumbs) do
      {label, _} -> label
      _ -> root_label
    end
  end

  # Based on https://daisyui.com/components/breadcrumb/
  attr :crumbs, :list, default: []
  attr :current, :string, default: nil
  attr :title, :string, default: nil
  attr :title_class, :string, default: "text-2xl font-bold text-base-content truncate min-w-0"
  attr :class, :string, default: nil

  def breadcrumbs(assigns) do
    ~H"""
    <.hierarchy_nav_popover
      root_label="Creators"
      root_path={~p"/creators"}
      root_icon="hero-home"
      crumbs={@crumbs}
      current={@current}
      title={@title}
      title_class={@title_class}
      class={@class}
      size={:sm}
    />
    """
  end

  @doc """
  Compact duration for ad/content lists.

  * under 1 minute — `:SS` (e.g. 15 → `:15`)
  * under 1 hour — `M:SS` (e.g. 90 → `1:30`)
  * 1 hour+ — `H:MM:SS` (e.g. 3661 → `1:01:01`)
  """
  def format_duration(seconds) when is_integer(seconds) or is_float(seconds) do
    seconds = max(round(seconds), 0)

    cond do
      seconds < 60 ->
        ":#{pad2(seconds)}"

      seconds < 3600 ->
        "#{div(seconds, 60)}:#{pad2(rem(seconds, 60))}"

      true ->
        hours = div(seconds, 3600)
        minutes = div(rem(seconds, 3600), 60)
        secs = rem(seconds, 60)
        "#{hours}:#{pad2(minutes)}:#{pad2(secs)}"
    end
  end

  defp pad2(n) when n < 10, do: "0#{n}"
  defp pad2(n), do: Integer.to_string(n)

  ## --------------------------
  ##      Pre-1.8 components
  ## -------------------------

  # The below components were generated when we first created the app with
  # Phoenix 1.7. New Phoenix 1.8 apps don't have them. We might want to
  # 'upgrade' them to use DaisyUI classes, if we want to keep them at all, but
  # that's non-urgent.

  @doc """
  Renders a backdrop overlay for modals and popovers.

  ## Examples

      <.backdrop id="my-modal-bg" />
      <.backdrop id="my-popover-bg" class="bg-black/50" />

  """
  attr :id, :string, required: true
  attr :class, :string, default: nil
  attr :rest, :global

  def backdrop(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "bg-base-300/80 backdrop-blur-sm fixed inset-0 z-0 transition-opacity",
        @class
      ]}
      aria-hidden="true"
      {@rest}
    />
    """
  end

  @doc """
  Renders a modal.

  The root uses `z-[150]` (not `z-50`) so the overlay stays above fixed
  bottom chrome (e.g. Qlink sponster strip, inline arqade full-pane shell
  at `z-[45]`, video overlays) when the modal is rendered from an earlier
  part of the DOM, such as a nested LiveView.

  ## Examples

      <.modal id="confirm-modal">
        This is a modal.
      </.modal>

  JS commands may be passed to the `:on_cancel` to configure
  the closing/cancel event, for example:

      <.modal id="confirm" on_cancel={JS.navigate(~p"/posts")}>
        This is another modal.
      </.modal>

  """
  attr :id, :string, required: true
  attr :show, :boolean, default: false
  attr :on_cancel, JS, default: %JS{}
  attr :close_on_click_away, :boolean, default: true
  attr :border_class, :string, default: "border border-base-300"
  # Width of the *centered* shell (e.g. `w-[min(100%,28rem)]`). Must live on
  # this wrapper — not the inner card — or `max-content` stays wide and the
  # card sits left/off-center. Do not nest a second bordered `rounded-box`.
  attr :panel_class, :string, default: nil

  attr :focus_first, :boolean,
    default: true,
    doc: "Focus the first focusable element on open. Off leaves focus where it was."

  slot :inner_block, required: true

  def modal(assigns) do
    ~H"""
    <div
      id={@id}
      phx-mounted={@show && show_modal(@id, focus_first: @focus_first)}
      phx-remove={hide_modal(@id)}
      data-cancel={@on_cancel}
      class="relative z-[150] hidden"
    >
      <.backdrop id={"#{@id}-bg"} />

      <!-- Modal Container -->
      <!--
        Bottom sheet on mobile, centered dialog from `md`. Content sets the
        width (`w-fit`); `max-w-[min(56rem,96%)]` only caps wide forms. Pass
        `panel_class` to fix the shell’s width explicitly.
      -->
      <div
        class="fixed inset-0 z-10 overflow-y-auto"
        aria-labelledby={"#{@id}-title"}
        aria-describedby={"#{@id}-description"}
        role="dialog"
        aria-modal="true"
        tabindex="0"
      >
        <div class="flex min-h-full justify-center max-md:items-end md:items-center md:p-4">
          <div class={[
            "mx-auto min-w-0",
            @panel_class || "w-fit md:max-w-[min(56rem,96%)]"
          ]}>
            <!-- Modal Card -->
            <.focus_wrap
              id={"#{@id}-container"}
              phx-window-keydown={JS.exec("data-cancel", to: "##{@id}")}
              phx-key="escape"
              phx-click-away={@close_on_click_away && JS.exec("data-cancel", to: "##{@id}")}
              class={[
                "relative hidden w-full overflow-hidden bg-base-100 rounded-t-box md:rounded-box shadow-2xl transition-all duration-200",
                "modal-sheet-safe-bottom",
                @border_class
              ]}
            >
              <!-- Close Button -->
              <div class="absolute top-4 right-4 z-10">
                <button
                  phx-click={JS.exec("data-cancel", to: "##{@id}")}
                  type="button"
                  class="btn btn-circle btn-ghost btn-sm hover:bg-base-200"
                  aria-label={gettext("close")}
                >
                  <.icon name="hero-x-mark" class="w-5 h-5" />
                </button>
              </div>

              <!-- Modal Content -->
              <div id={"#{@id}-content"} class="p-0">
                {render_slot(@inner_block)}
              </div>
            </.focus_wrap>
          </div>
        </div>
      </div>
    </div>
    """
  end

  def show_modal(js \\ %JS{}, id)

  def show_modal(id, opts) when is_binary(id) and is_list(opts) do
    js = open_modal(%JS{}, id)

    if Keyword.get(opts, :focus_first, true),
      do: JS.focus_first(js, to: "##{id}-content"),
      else: js
  end

  def show_modal(js, id) when is_binary(id) do
    js
    |> open_modal(id)
    |> JS.focus_first(to: "##{id}-content")
  end

  defp open_modal(js, id) do
    js
    |> JS.show(to: "##{id}")
    |> JS.show(
      to: "##{id}-bg",
      time: 200,
      transition: {"transition-opacity ease-out duration-200", "opacity-0", "opacity-100"}
    )
    |> show("##{id}-container")
    |> JS.add_class("overflow-hidden", to: "body")
  end

  def hide_modal(js \\ %JS{}, id) do
    js
    |> JS.hide(
      to: "##{id}-bg",
      transition: {"transition-opacity ease-in duration-150", "opacity-100", "opacity-0"}
    )
    |> hide("##{id}-container")
    |> JS.hide(to: "##{id}", transition: {"block", "block", "hidden"})
    |> JS.remove_class("overflow-hidden", to: "body")
    |> JS.pop_focus()
  end

  @doc """
  InstaTip amount button grid. Shared by InstaTipComponents and SplitComponents
  to avoid circular dependencies.

  Enablement uses `available_to_tip` (activity), not `wallet_balance`
  (spendable). Anonymous viewers pass `available_to_tip` nil so buttons
  stay tappable and `initiate_insta_tip` opens Connect.
  """
  attr :amounts, :list, required: true
  attr :wallet_balance, :any, required: true
  attr :available_to_tip, :any, default: nil
  attr :target, :any, default: nil
  attr :add_class, :string, default: nil
  attr :recipient_id, :integer, default: nil

  def insta_tip_button_group(assigns) do
    tippable = tip_notice_tippable(assigns.available_to_tip)

    assigns =
      assign(assigns,
        tip_notice_tippable: tippable,
        tip_notice_credit: tip_notice_credit(tippable, assigns.wallet_balance)
      )

    ~H"""
    <div class={["flex flex-col items-center", @add_class]}>
      <div class="grid grid-cols-2 sm:grid-cols-4 gap-3 justify-items-center">
        <%= for amount <- @amounts do %>
          <% enabled? = insta_tip_amount_enabled?(@available_to_tip, amount) %>
          <%!-- Wrapper carries not-allowed: disabled buttons ignore cursor CSS. --%>
          <span class={["inline-flex", not enabled? && "cursor-not-allowed"]}>
            <button
              type="button"
              phx-click="initiate_insta_tip"
              phx-target={@target}
              phx-value-amount={amount}
              phx-value-recipient-id={@recipient_id}
              disabled={not enabled?}
              class={[
                "btn-widget btn-circle btn-lg p-8 shrink-0 text-lg font-semibold tabular-amount",
                not enabled? && "opacity-40 pointer-events-none"
              ]}
            >
              <span>
                <%= case to_string(amount) do %>
                  <% "2.00" -> %>
                    $2
                  <% "1.00" -> %>
                    $1
                  <% "0.50" -> %>
                    50¢
                  <% "0.25" -> %>
                    25¢
                  <% _ -> %>
                    ${amount}
                <% end %>
              </span>
            </button>
          </span>
        <% end %>
      </div>
      <p class="mt-3 text-center text-xs text-base-content/50">
        <span class="font-semibold">
          {QlariusWeb.Money.format_usd(@tip_notice_tippable)}
        </span>
        available for tipping. {QlariusWeb.Money.format_usd(@tip_notice_credit)} wallet credit excluded.
      </p>
    </div>
    """
  end

  @doc """
  InstaTip strip. Shows only the activity amount that can be tipped.
  Full wallet is already in the host chrome (header / footer).
  """
  attr :id, :string, required: true
  attr :wallet_balance, :any, required: true
  attr :available_to_tip, :any, default: nil

  def insta_tip_funds_line(assigns) do
    assigns = assign(assigns, :credit_excluded, credit_excluded(assigns))

    ~H"""
    <div class="mb-4 flex flex-col items-center gap-0.5 text-center">
      <div class="text-base-content/70 text-sm inline-flex flex-wrap items-center justify-center gap-1">
        Wallet available for tipping
        <.icon name="hero-arrow-right" class="w-4 h-4 inline-block shrink-0" />
        <span id={@id} class="font-semibold text-base-content">
          {QlariusWeb.Money.format_usd(@available_to_tip || Decimal.new("0.00"))}
        </span>
      </div>
      <p :if={@credit_excluded} class="text-xs text-base-content/50">
        Credit amount ({QlariusWeb.Money.format_usd(@credit_excluded)}) excluded
      </p>
    </div>
    """
  end

  defp insta_tip_amount_enabled?(nil, _amount), do: true

  defp insta_tip_amount_enabled?(available_to_tip, amount) do
    Decimal.compare(to_tip_decimal(available_to_tip), to_tip_decimal(amount)) != :lt
  end

  defp tip_notice_tippable(nil), do: Decimal.new("0.00")
  defp tip_notice_tippable(available_to_tip), do: to_tip_decimal(available_to_tip)

  # Real wallet credit = spendable minus tippable activity funds.
  defp tip_notice_credit(_tippable, nil), do: Decimal.new("0.00")

  defp tip_notice_credit(tippable, wallet_balance) do
    credit = Decimal.sub(to_tip_decimal(wallet_balance), tippable)

    if Decimal.compare(credit, Decimal.new("0")) == :gt do
      credit
    else
      Decimal.new("0.00")
    end
  end

  defp credit_excluded(%{available_to_tip: tippable, wallet_balance: wallet})
       when not is_nil(tippable) and not is_nil(wallet) do
    credit = tip_notice_credit(to_tip_decimal(tippable), wallet)

    if Decimal.compare(credit, Decimal.new("0")) == :gt do
      credit
    end
  end

  defp credit_excluded(_), do: nil

  defp to_tip_decimal(%Decimal{} = n), do: n
  defp to_tip_decimal(n) when is_binary(n), do: Decimal.new(n)
  defp to_tip_decimal(n) when is_integer(n), do: Decimal.new(n)
  defp to_tip_decimal(n) when is_float(n), do: Decimal.from_float(n)
  defp to_tip_decimal(_), do: Decimal.new("0.00")

  ## --------------------
  ##      CUSTOM
  ## --------------------

  @doc """
  Renders a popover with configurable placement, trigger behavior, and content.

  Positioning: Floating UI (`Popover` in `assets/js`). `floating_width_cap_frac_md` optionally caps `max-width` on wide screens (two-column + fixed).

  ## Examples

      <.popover id="help-tip" placement="top" trigger_type="hover">
        <:trigger>
          <.icon name="hero-information-circle" class="w-4 h-4 cursor-help" />
        </:trigger>
        <:content>
          <p class="text-sm max-w-xs">Helpful information here.</p>
        </:content>
      </.popover>

      <.popover id="topup-options" placement="bottom-start" trigger_type="click">
        <:trigger>
          <button class="btn btn-sm btn-primary">Top Up</button>
        </:trigger>
        <:content>
          <ul class="menu menu-sm w-48">
            <li><a>Watch Ads</a></li>
            <li><a>Gift Card</a></li>
          </ul>
        </:content>
      </.popover>
  """
  attr :id, :string, required: true, doc: "unique identifier for the popover instance"

  attr :placement, :string,
    default: "bottom",
    doc: "Floating UI placement: top, bottom, left, right, and -start/-end variants"

  attr :trigger_type, :string,
    default: "click",
    values: ["click", "hover", "focus"],
    doc: "how the popover is activated"

  attr :offset, :integer, default: 8, doc: "pixel distance from trigger element"

  attr :position_strategy, :string,
    default: "absolute",
    values: ~w(absolute fixed),
    doc:
      "use fixed to position vs viewport/iframe and avoid clipping from overflow auto/hidden parents (per Floating UI strategy)"

  attr :arrow_align, :string,
    default: "reference",
    values: ~w(reference end),
    doc:
      "end: keep the popover tail on the bottom-right (for top placement) / top-right (for bottom) to point at the trigger"

  attr :shift_padding, :integer,
    default: 8,
    doc: "viewport edge inset for shift/size; hook uses extra top for top* placements"

  attr :flip, :boolean,
    default: true,
    doc:
      "if false, disable flip middleware so placement stays on the initial side (e.g. top stays top)"

  attr :root_class, :string,
    default: "relative inline-block",
    doc:
      "class on the hook root (e.g. block w-full to size the popover content panel to a wide ancestor)"

  attr :trigger_class, :string,
    default: "group",
    doc: "class on the [data-popover-trigger] element that wraps the trigger slot"

  attr :class, :string,
    default: nil,
    doc:
      "content panel classes; with flex, open :content immediately before the first child (no leading whitespace)"

  attr :role, :string,
    default: "dialog",
    values: ["dialog", "tooltip"],
    doc: "ARIA role for the content panel"

  attr :floating_width_cap_frac_md, :any,
    default: nil,
    doc:
      "md+ (768px+): min(available, viewport*frac - 80) for max-width, e.g. 0.5 in a 50/50 two-column row"

  attr :floating_height_cap, :integer,
    default: nil,
    doc: "tallest the panel may get, in px; it still shrinks to fit the space it has"

  attr :use_floating_size, :boolean,
    default: true,
    doc:
      "when false, the Popover hook skips Floating UI `size` middleware so the panel is not given " <>
        "viewport-derived max-width/max-height (keeps compact menus identical across hosts)"

  slot :trigger, required: true, doc: "the element that opens the popover"

  slot :content,
    required: true,
    doc: "panel body; with flex on the panel, keep :content flush to the first node"

  def popover(assigns) do
    ~H"""
    <div
      id={@id}
      phx-hook="Popover"
      data-placement={@placement}
      data-trigger={@trigger_type}
      data-offset={to_string(@offset)}
      data-shift-padding={to_string(@shift_padding)}
      data-flip={if @flip, do: "true", else: "false"}
      data-position-strategy={@position_strategy}
      data-popover-arrow-align={@arrow_align}
      data-floating-width-cap-frac-md={
        if @floating_width_cap_frac_md, do: to_string(@floating_width_cap_frac_md)
      }
      data-floating-height-cap={@floating_height_cap}
      data-popover-use-floating-size={if @use_floating_size, do: "true", else: "false"}
      class={@root_class}
    >
      <div
        class={@trigger_class}
        data-popover-trigger
        aria-haspopup="true"
        aria-expanded="false"
        aria-controls={"#{@id}-content"}
      >
        {render_slot(@trigger)}
      </div>
      <div
        id={"#{@id}-content"}
        data-popover-content
        role={@role}
        class={[
          if(@position_strategy == "fixed", do: "fixed z-[80]", else: "absolute z-50"),
          "bg-base-100 border border-base-300 rounded-lg shadow-lg",
          "transition-opacity duration-150 ease-in-out",
          "hidden opacity-0",
          @class
        ]}
      >
        {render_slot(@content)}
        <div
          data-popover-arrow
          class={[
            "absolute w-2 h-2 z-10 bg-base-100 rotate-45",
            "data-[side=bottom]:border-b data-[side=bottom]:border-r data-[side=bottom]:border-base-300",
            "data-[side=top]:border-t data-[side=top]:border-l data-[side=top]:border-base-300",
            "data-[side=left]:border-b data-[side=left]:border-l data-[side=left]:border-base-300",
            "data-[side=right]:border-t data-[side=right]:border-r data-[side=right]:border-base-300"
          ]}
        />
      </div>
    </div>
    """
  end
end
