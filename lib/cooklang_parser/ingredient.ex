defmodule CooklangParser.Ingredient do
  @moduledoc """
  An ingredient, written as `@name{quantity%unit}(preparation)`.

  `:scaling_locked` is true when the quantity is prefixed with `=`, as in
  `@salt{=1%tsp}`, which tells consumers not to scale that ingredient with
  recipe servings. A lone `=`, as in `@salt{=}`, locks an ingredient that has
  no quantity.

  `:reference` is the path of a referenced recipe, as in `@./sauces/pesto{}`.
  """

  @enforce_keys [:name]
  defstruct [
    :name,
    :quantity,
    :unit,
    :preparation,
    :reference,
    optional: false,
    scaling_locked: false
  ]

  @type t :: %__MODULE__{
          name: String.t(),
          quantity: CooklangParser.quantity() | nil,
          unit: String.t() | nil,
          preparation: String.t() | nil,
          reference: String.t() | nil,
          optional: boolean(),
          scaling_locked: boolean()
        }
end
