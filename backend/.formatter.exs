[
  import_deps: [:ash_phoenix, :ash_sqlite, :ash, :reactor, :ecto, :ecto_sql, :phoenix],
  subdirectories: ["priv/*/migrations"],
  plugins: [Spark.Formatter, Phoenix.LiveView.HTMLFormatter],
  inputs: ["*.{heex,ex,exs}", "{config,credo,lib,test}/**/*.{heex,ex,exs}", "priv/*/seeds.exs"]
]
