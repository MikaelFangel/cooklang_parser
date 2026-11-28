defmodule CooklangParser.Range do
  @moduledoc """
  A range of quantities, written as `{2-3}`.

  Only parsed when the `:range_values` extension is enabled.

  The ends are kept as written, so `{3-2}` has a `:start` of `3` and an `:end` of `2`.
  """

  @enforce_keys [:start, :end]
  defstruct [:start, :end]

  @type t :: %__MODULE__{start: number(), end: number()}
end
