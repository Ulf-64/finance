defmodule Finance.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    add_log_file_handler()

    children =
      [
        Finance.Repo,
        {Phoenix.PubSub, name: Finance.PubSub},
        {Task.Supervisor, name: Finance.TaskSupervisor},
        Finance.Banking.PinCache,
        Finance.Jido,
        {Oban, Application.fetch_env!(:finance, Oban)}
      ] ++ error_healer()

    case Supervisor.start_link(children, strategy: :one_for_one, name: Finance.Supervisor) do
      {:ok, _} = ok ->
        # Default categories are seeded per user at registration (see
        # Finance.Accounts.register_user/1), not globally on boot.
        ensure_classification_agent()
        ensure_contract_agent()
        ensure_notification_agent()
        seed_demo()

        ok

      other ->
        other
    end
  end

  # In demo mode every start begins with fresh demo data (dates relative to
  # today). Runs before the endpoint starts, so the login works right away.
  defp seed_demo do
    if Finance.Demo.enabled?(), do: Finance.Demo.seed!(reset: true)
  end

  # Mirrors all log output into the configured file so it can be read on the
  # Interna page. Rotates at 10 MB and keeps 5 old files. Added first so that
  # a failing start (e.g. the Repo) is logged to the file, too.
  defp add_log_file_handler do
    case Application.get_env(:finance, :log_file) do
      nil ->
        :ok

      path ->
        File.mkdir_p!(Path.dirname(path))

        :logger.add_handler(:log_file, :logger_std_h, %{
          config: %{
            file: String.to_charlist(path),
            max_no_bytes: 10_000_000,
            max_no_files: 5
          },
          formatter: Logger.default_formatter(colors: [enabled: false])
        })
    end
  end

  # The healer files GitLab issues; without GitLab credentials it would only
  # log failures, so it is started only when they are configured.
  defp error_healer do
    case ErrorHealer.Config.gitlab() do
      {:ok, _} -> [ErrorHealer.Supervisor]
      {:error, :not_configured} -> []
    end
  end

  defp ensure_classification_agent do
    alias Finance.Transactions.ClassificationAgent

    case Finance.Jido.whereis(ClassificationAgent.id()) do
      pid when is_pid(pid) -> :ok
      _ -> Finance.Jido.start_agent(ClassificationAgent, id: ClassificationAgent.id())
    end
  end

  defp ensure_contract_agent do
    alias Finance.Contracts.ContractAgent

    case Finance.Jido.whereis(ContractAgent.id()) do
      pid when is_pid(pid) -> :ok
      _ -> Finance.Jido.start_agent(ContractAgent, id: ContractAgent.id())
    end
  end

  defp ensure_notification_agent do
    alias Finance.Notifications.NotificationAgent

    case Finance.Jido.whereis(NotificationAgent.id()) do
      pid when is_pid(pid) -> :ok
      _ -> Finance.Jido.start_agent(NotificationAgent, id: NotificationAgent.id())
    end
  end
end
