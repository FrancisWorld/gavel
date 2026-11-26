defmodule Gavel.Auctions.Supervisor do
  @moduledoc """
  Supervision tree for the auction runtime.

  `:rest_for_one` because the order matters: if the registry dies every auction
  process must be restarted so they re-register, and recovery has to run again
  after that.
  """

  use Supervisor

  alias Gavel.Auctions.{Recovery, Runtime}

  def start_link(opts) do
    Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(opts) do
    recover? = Keyword.get(opts, :recover, true)

    children =
      [
        {Registry, keys: :unique, name: Runtime.registry()},
        {DynamicSupervisor,
         strategy: :one_for_one, name: Runtime.supervisor(), max_restarts: 50, max_seconds: 5}
      ] ++ if(recover?, do: [Recovery], else: [])

    Supervisor.init(children, strategy: :rest_for_one)
  end
end
