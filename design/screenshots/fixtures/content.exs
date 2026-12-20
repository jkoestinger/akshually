defmodule Shots.Content do
  @moduledoc "The sample project: one code sample, one markdown sample, and the odd files."

  def retry_old do
    ~S'''
    defmodule Relay.Retry do
      @moduledoc """
      Runs a function again when it fails.
      """

      @max_attempts 3

      @type result :: {:ok, term()} | {:error, term()}

      @doc "Runs `fun` until it answers `{:ok, value}`, at most three times."
      @spec run((-> result())) :: result()
      def run(fun) do
        attempt(fun, 1)
      end

      defp attempt(fun, count) do
        case fun.() do
          {:ok, value} ->
            {:ok, value}

          {:error, reason} when count < @max_attempts ->
            Process.sleep(100)
            attempt(fun, count + 1)

          {:error, reason} ->
            {:error, reason}
        end
      end

      # Whether the failure is worth another attempt.
      defp transient?(:timeout), do: true
      defp transient?(:closed), do: true
      defp transient?(_reason), do: false

      def describe(count) do
        "gave up after #{count} attempts"
      end
    end
    '''
  end

  def retry_new do
    ~S'''
    defmodule Relay.Retry do
      @moduledoc """
      Runs a function again when it fails, waiting longer before each attempt.
      """

      alias Relay.Backoff

      @max_attempts 5

      @type result :: {:ok, term()} | {:error, term()}

      @doc "Runs `fun` until it answers `{:ok, value}`, at most `:attempts` times."
      @spec run((-> result()), keyword()) :: result()
      def run(fun, opts \\ []) do
        attempt(fun, 1, Keyword.get(opts, :attempts, @max_attempts))
      end

      defp attempt(fun, count, max) do
        case fun.() do
          {:ok, value} ->
            {:ok, value}

          {:error, reason} when count < max ->
            if transient?(reason), do: Process.sleep(Backoff.delay(count, base: 100, cap: 5_000, jitter: 0.2)), else: :ok
            attempt(fun, count + 1, max)

          {:error, reason} ->
            {:error, {reason, describe(count)}}
        end
      end

      # Whether the failure is worth another attempt.
      defp transient?(:timeout), do: true
      defp transient?(:closed), do: true
      defp transient?({:status, status}) when status in 500..599, do: true
      defp transient?(_reason), do: false

      def describe(count) do
        "gave up after #{count} attempts"
      end
    end
    '''
  end

  # What the agent makes of it after the first Round: `describe/1` is gone.
  def retry_newer do
    retry_new()
    |> String.replace(
      "\n  def describe(count) do\n    \"gave up after \#{count} attempts\"\n  end\n",
      ""
    )
    |> String.replace("{:error, {reason, describe(count)}}", "{:error, {reason, count}}")
  end

  def backoff do
    ~S'''
    defmodule Relay.Backoff do
      @moduledoc "How long to wait before an attempt: twice as long each time, up to a cap."

      @doc "The delay in milliseconds before attempt `count + 1`."
      @spec delay(pos_integer(), keyword()) :: non_neg_integer()
      def delay(count, opts) do
        base = Keyword.fetch!(opts, :base)
        cap = Keyword.get(opts, :cap, 30_000)
        jitter = Keyword.get(opts, :jitter, 0.0)

        raw = min(cap, base * Integer.pow(2, count - 1))
        round(raw * (1 + jitter * (:rand.uniform() - 0.5)))
      end
    end
    '''
  end

  def legacy do
    ~S'''
    defmodule Relay.Legacy do
      @moduledoc false

      def retry_forever(fun) do
        case fun.() do
          {:ok, value} -> value
          _error -> retry_forever(fun)
        end
      end
    end
    '''
  end

  def readme_old do
    ~S'''
    # Relay

    Relay sends webhooks and tries again when the receiver is down.

    ## Retries

    A delivery that fails is tried three times, 100 ms apart.

    - `timeout`: the receiver did not answer in time
    - `closed`: the receiver closed the connection

    Anything else is given up on at once.

    ## Configuration

    | Key | Default | Meaning |
    | --- | --- | --- |
    | `attempts` | 3 | How many times a delivery is tried |

    ```elixir
    Relay.Retry.run(fn -> deliver(hook) end)
    ```

    ## Legacy

    `Relay.Legacy.retry_forever/1` never gives up. Do not use it in new code.

    > Deliveries are not ordered: a retry can arrive after a newer event.

    See the [changelog](CHANGELOG.md) for what changed.
    '''
  end

  def readme_new do
    ~S'''
    # Relay

    Relay sends webhooks and tries again when the receiver is down.

    ## Retries

    A delivery that fails is tried up to five times. The wait doubles after each attempt, from 100 ms up to 5 s, with a little jitter so that deliveries don't come back all at once.

    - `timeout`: the receiver did not answer in time
    - `closed`: the receiver closed the connection
    - a `5xx` status: the receiver is having a bad moment

    Anything else is given up on at once.

    ## Configuration

    | Key | Default | Meaning |
    | --- | --- | --- |
    | `attempts` | 5 | How many times a delivery is tried |
    | `base` | 100 | The first wait, in milliseconds |
    | `cap` | 5000 | The longest wait, in milliseconds |

    ```elixir
    Relay.Retry.run(fn -> deliver(hook) end, attempts: 8)
    ```

    > Deliveries are not ordered: a retry can arrive after a newer event.

    See the [changelog](CHANGELOG.md) for what changed.
    '''
  end

  def lock(version) do
    ~s'''
    {
      "name": "relay-docs",
      "lockfileVersion": 3,
      "packages": {
        "node_modules/markdown-it": {
          "version": "#{version}",
          "resolved": "https://registry.npmjs.org/markdown-it/-/markdown-it-#{version}.tgz"
        }
      }
    }
    '''
  end

  def words(count), do: Enum.map_join(1..count, &"word-#{&1}\n")

  def png(seed), do: <<0x89, "PNG", 13, 10, 26, 10, 0, 0, 0, seed, 0, 255, 0, 1, 2, 3>>
end
