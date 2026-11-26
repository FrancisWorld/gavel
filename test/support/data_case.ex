defmodule Gavel.DataCase do
  @moduledoc """
  This module defines the setup for tests requiring
  access to the application's data layer.

  You may define functions here to be used as helpers in
  your tests.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use Gavel.DataCase, async: true`, although
  this option is not recommended for other databases.
  """

  use ExUnit.CaseTemplate

  alias Ecto.Adapters.SQL.Sandbox

  using do
    quote do
      alias Gavel.Repo

      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import Gavel.DataCase
      import Gavel.Fixtures
    end
  end

  setup tags do
    Gavel.DataCase.setup_sandbox(tags)
    :ok
  end

  @doc """
  Sets up the sandbox based on the test tags.
  """
  def setup_sandbox(tags) do
    pid = Sandbox.start_owner!(Gavel.Repo, shared: not tags[:async])
    on_exit(fn -> Sandbox.stop_owner(pid) end)
    # Registered after the sandbox owner, so it runs first: auction processes must not
    # outlive the data they were started against.
    on_exit(&stop_auction_processes/0)
  end

  @doc "Terminates every running auction process and waits until they are gone."
  def stop_auction_processes do
    for {_, pid, _, _} <- DynamicSupervisor.which_children(Gavel.Auctions.DynamicSupervisor) do
      ref = Process.monitor(pid)
      DynamicSupervisor.terminate_child(Gavel.Auctions.DynamicSupervisor, pid)

      receive do
        {:DOWN, ^ref, _, _, _} -> :ok
      after
        1_000 -> :ok
      end
    end
  end

  @doc """
  A helper that transforms changeset errors into a map of messages.

      assert {:error, changeset} = Accounts.create_user(%{password: "short"})
      assert "password is too short" in errors_on(changeset).password
      assert %{password: ["password is too short"]} = errors_on(changeset)

  """
  def errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end
end
