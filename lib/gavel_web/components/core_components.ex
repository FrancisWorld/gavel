defmodule GavelWeb.CoreComponents do
  @moduledoc """
  Small set of accessible building blocks: flash messages, buttons and form inputs.
  Styling lives in `assets/css/app.css`.
  """
  use Phoenix.Component

  alias Phoenix.LiveView.JS

  attr :flash, :map, required: true

  def flash_group(assigns) do
    ~H"""
    <div id="flash-group" class="flash-group">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />
    </div>
    """
  end

  attr :kind, :atom, values: [:info, :error], required: true
  attr :flash, :map, required: true

  def flash(assigns) do
    assigns = assign(assigns, :message, Phoenix.Flash.get(assigns.flash, assigns.kind))

    ~H"""
    <div
      :if={@message}
      id={"flash-#{@kind}"}
      class={["flash", "flash--#{@kind}"]}
      role={if @kind == :error, do: "alert", else: "status"}
      phx-click={JS.push("lv:clear-flash", value: %{key: @kind})}
    >
      <p>{@message}</p>
      <button type="button" class="flash__close" aria-label="Dismiss message">&times;</button>
    </div>
    """
  end

  attr :type, :string, default: "button"
  attr :variant, :string, default: "primary", values: ~w(primary ghost)
  attr :class, :any, default: nil
  attr :rest, :global, include: ~w(disabled form name value)
  slot :inner_block, required: true

  def button(assigns) do
    ~H"""
    <button type={@type} class={["btn", "btn--#{@variant}", @class]} {@rest}>
      {render_slot(@inner_block)}
    </button>
    """
  end

  attr :id, :any, default: nil
  attr :name, :any
  attr :label, :string, default: nil
  attr :value, :any
  attr :type, :string, default: "text", values: ~w(text textarea number hidden)
  attr :field, Phoenix.HTML.FormField
  attr :errors, :list, default: []
  attr :hint, :string, default: nil
  attr :prefix, :string, default: nil

  attr :rest, :global,
    include: ~w(autocomplete inputmode maxlength min max required rows step placeholder)

  def input(%{field: %Phoenix.HTML.FormField{} = field} = assigns) do
    errors = if Phoenix.Component.used_input?(field), do: field.errors, else: []

    assigns
    |> assign(field: nil, id: assigns.id || field.id)
    |> assign(:errors, Enum.map(errors, &translate_error/1))
    |> assign_new(:name, fn -> field.name end)
    |> assign_new(:value, fn -> field.value end)
    |> input()
  end

  def input(%{type: "hidden"} = assigns) do
    ~H"""
    <input
      type="hidden"
      id={@id}
      name={@name}
      value={Phoenix.HTML.Form.normalize_value("hidden", @value)}
    />
    """
  end

  def input(assigns) do
    assigns = assign(assigns, :described_by, describedby(assigns))

    ~H"""
    <div class="field">
      <label for={@id} class="field__label">{@label}</label>
      <div class={["field__control", @prefix && "field__control--prefixed"]}>
        <span :if={@prefix} class="field__prefix" aria-hidden="true">{@prefix}</span>
        <%= if @type == "textarea" do %>
          <textarea
            id={@id}
            name={@name}
            class="input"
            aria-invalid={@errors != [] && "true"}
            aria-describedby={@described_by}
            {@rest}
          >{Phoenix.HTML.Form.normalize_value("textarea", @value)}</textarea>
        <% else %>
          <input
            type={@type}
            id={@id}
            name={@name}
            value={Phoenix.HTML.Form.normalize_value(@type, @value)}
            class="input"
            aria-invalid={@errors != [] && "true"}
            aria-describedby={@described_by}
            {@rest}
          />
        <% end %>
      </div>
      <p :if={@hint} id={"#{@id}-hint"} class="field__hint">{@hint}</p>
      <p :for={msg <- @errors} id={"#{@id}-error"} class="field__error">
        <span class="visually-hidden">Error:</span> {msg}
      </p>
    </div>
    """
  end

  defp describedby(%{id: id, hint: hint, errors: errors}) do
    [hint && "#{id}-hint", errors != [] && "#{id}-error"]
    |> Enum.filter(& &1)
    |> case do
      [] -> nil
      ids -> Enum.join(ids, " ")
    end
  end

  defp translate_error({msg, opts}) do
    Enum.reduce(opts, msg, fn {key, value}, acc ->
      String.replace(acc, "%{#{key}}", fn _ -> to_string(value) end)
    end)
  end
end
