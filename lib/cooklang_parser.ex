defmodule CooklangParser do
  @moduledoc """
  Implementation of Cooklang.

  ## Differences

  These are the differences compared to the Cooklang canonical tests.

    - The front matter is parsed as strict YAML, so keys need `key: value`
      syntax. `key     :value` is an error.
    - Leading zeros in numbers are ignored, as in maths. `{01/2}` is
      parsed as `0.5` rather than kept as the text `"01/2"`.
    - A lone `=` locks the scaling of an ingredient without a quantity.
      `@salt{=}` is parsed as `salt` with `scaling_locked: true` and no
      quantity, where the spec requires a quantity after the `=`.
    - The scaling lock is only recorded on ingredients. The `=` is accepted
      and dropped for cookware and timers, so `#pan{=1}` has the quantity `1`
      and `~{=5%min}` the quantity `5`.
  """
  import NimbleParsec

  alias CooklangParser.{Comment, Cookware, Ingredient, Note, Recipe, Section, Step, Timer}

  @typedoc """
  The amount of something without a unit.

  `String.t()` is used for anything that cannot be parsed as a number or a range.
  """
  @type quantity :: integer() | float() | CooklangParser.Range.t() | String.t()

  @extensions []

  whitespace = ascii_string([?\s, ?\t], min: 1)
  newline = choice([string("\r\n"), string("\n")])
  line_content = utf8_string([not: ?\r, not: ?\n], min: 0)
  digits = ascii_string([?0..?9], min: 1)
  sign = optional(ascii_string([?+, ?-], 1))

  int =
    sign
    |> concat(digits)
    |> reduce({Enum, :join, []})
    |> map({String, :to_integer, []})

  float =
    sign
    |> choice([digits |> string("."), string(".") |> replace("0.")])
    |> concat(digits)
    |> reduce({Enum, :join, []})
    |> map({String, :to_float, []})

  fraction =
    int
    |> optional(ignore(whitespace) |> integer(min: 1))
    |> ignore(optional(whitespace) |> string("/") |> optional(whitespace))
    |> ignore(optional(ascii_string([?0], min: 1)))
    |> integer(min: 1)
    |> post_traverse({:build_fraction, []})

  number = choice([fraction, float, int])

  range_end = lookahead_not(ascii_char([?+, ?-])) |> concat(number)

  range =
    range_end
    |> ignore(optional(whitespace))
    |> ignore(choice([string("-"), string("–"), string("—")]))
    |> ignore(optional(whitespace))
    |> concat(range_end)
    |> reduce({:build_range, []})

  defparsecp(:number_value, number |> eos())
  defparsecp(:range_value, range |> eos())

  metadata =
    ignore(string("---") |> optional(whitespace) |> concat(newline))
    |> repeat(
      lookahead_not(string("---"))
      |> concat(line_content)
      |> concat(newline |> replace("\n"))
    )
    |> ignore(string("---") |> optional(whitespace) |> optional(newline))
    |> post_traverse({:parse_yaml, []})
    |> unwrap_and_tag(:metadata)

  defcombinatorp(
    :comment,
    ignore(string("--"))
    |> lookahead_not(string("-"))
    |> concat(line_content)
    |> map({String, :trim, []})
    |> unwrap_and_tag(:text)
    |> reduce({:build_struct, [Comment]})
    |> post_traverse({:filter_comment, []})
  )

  defcombinatorp(
    :block_comment,
    ignore(string("[-"))
    |> repeat(lookahead_not(string("-]")) |> choice([newline, utf8_char(not: ?\r)]))
    |> ignore(string("-]"))
    |> reduce({List, :to_string, []})
    |> map({String, :trim, []})
    |> unwrap_and_tag(:text)
    |> reduce({:build_struct, [Comment]})
    |> post_traverse({:filter_comment, []})
  )

  section_name =
    repeat(
      choice([
        parsec(:block_comment),
        utf8_string([not: ?=, not: ?-, not: ?[, not: ?\r, not: ?\n], min: 1),
        lookahead_not(parsec(:comment)) |> ascii_string([?-], min: 1),
        string("[")
      ])
    )

  section =
    ignore(times(string("="), min: 1))
    |> concat(section_name)
    |> ignore(repeat(string("=")))
    |> repeat(choice([ignore(whitespace), parsec(:block_comment), parsec(:comment)]))
    |> lookahead(choice([newline, eos()]))
    |> post_traverse({:build_section, []})

  preparation =
    ignore(string("(") |> optional(whitespace))
    |> utf8_string([not: ?\), not: ?\r, not: ?\n], min: 1)
    |> ignore(string(")"))
    |> map({String, :trim, []})
    |> unwrap_and_tag(:preparation)

  defcombinatorp(
    :quantity,
    ignore(optional(whitespace))
    |> utf8_string([not: ?%, not: ?}, not: ?\r, not: ?\n], min: 1)
    |> post_traverse({:build_quantity, []})
    |> unwrap_and_tag(:quantity)
  )

  unit =
    ignore(optional(whitespace))
    |> utf8_string([not: ?}, not: ?\r, not: ?\n], min: 1)
    |> map({String, :trim, []})
    |> unwrap_and_tag(:unit)

  scaling_lock =
    optional(whitespace)
    |> string("=")
    |> replace({:scaling_locked, true})

  amount =
    ignore(string("{"))
    |> optional(scaling_lock)
    |> optional(parsec(:quantity) |> optional(ignore(string("%")) |> optional(unit)))
    |> ignore(optional(whitespace) |> string("}"))

  duration =
    ignore(string("{"))
    |> optional(scaling_lock)
    |> concat(parsec(:quantity))
    |> optional(ignore(string("%")) |> optional(unit))
    |> ignore(optional(whitespace) |> string("}"))

  defcombinatorp(
    :multi_word_name,
    lookahead_not(utf8_char([?\s, ?\t]))
    |> utf8_string([not: ?{, not: ?@, not: ?#, not: ?~, not: ?\r, not: ?\n], min: 1)
    |> map({String, :trim_trailing, []})
    |> unwrap_and_tag(:name)
  )

  non_word_chars =
    Enum.concat(0..0xD7FF, 0xE000..0x10FFFF)
    |> Enum.filter(&Regex.match?(~r/[\s\p{Zs}\p{P}~>+|=]/u, <<&1::utf8>>))
    |> Enum.reduce([], fn
      char, [first..last//1 | ranges] when char == last + 1 -> [first..char | ranges]
      char, ranges -> [char..char | ranges]
    end)
    |> Enum.map(&{:not, &1})

  defcombinatorp(
    :single_word_name,
    utf8_string(non_word_chars, min: 1)
    |> unwrap_and_tag(:name)
  )

  optional_marker =
    string("?")
    |> replace({:optional, true})

  ingredient =
    ignore(string("@"))
    |> optional(optional_marker)
    |> choice([
      parsec(:multi_word_name) |> concat(amount),
      parsec(:single_word_name) |> optional(amount)
    ])
    |> optional(preparation)
    |> reduce({:build_ingredient, []})

  cookware =
    ignore(string("#"))
    |> optional(optional_marker)
    |> choice([
      parsec(:multi_word_name) |> concat(amount),
      parsec(:single_word_name) |> optional(amount)
    ])
    |> reduce({:build_unlocked, [Cookware]})

  timer =
    ignore(string("~"))
    |> choice([
      parsec(:multi_word_name) |> concat(duration),
      parsec(:single_word_name) |> optional(duration),
      duration
    ])
    |> reduce({:build_unlocked, [Timer]})

  line_break =
    string("\\")
    |> concat(newline)
    |> replace("\n")

  text =
    choice([
      utf8_string(
        [not: ?@, not: ?#, not: ?~, not: ?-, not: ?\\, not: ?[, not: ?\r, not: ?\n],
        min: 1
      ),
      string("@"),
      string("#"),
      string("~"),
      ascii_string([?-], min: 1),
      string("\\"),
      string("[")
    ])

  defcombinatorp(
    :empty_line,
    repeat(choice([ignore(whitespace), parsec(:comment), parsec(:block_comment)]))
    |> choice([ignore(newline), eos()])
  )

  line_join =
    newline
    |> lookahead_not(choice([parsec(:empty_line), string("=")]))
    |> replace(" ")

  note_line = ignore(optional(string(">") |> optional(whitespace))) |> concat(line_content)

  note =
    lookahead(string(">"))
    |> concat(note_line)
    |> repeat(line_join |> concat(note_line))
    |> reduce({Enum, :join, []})
    |> map({String, :trim, []})
    |> unwrap_and_tag(:text)
    |> reduce({:build_struct, [Note]})

  defcombinatorp(
    :inline,
    choice([
      parsec(:comment),
      parsec(:block_comment),
      ingredient,
      cookware,
      timer,
      line_break,
      text
    ])
  )

  step =
    times(choice([parsec(:inline), line_join]), min: 1)
    |> reduce({:merge_text, []})
    |> unwrap_and_tag(:fragments)
    |> reduce({:build_struct, [Step]})

  single_line_step =
    lookahead(string("="))
    |> times(parsec(:inline), min: 1)
    |> reduce({:merge_text, []})
    |> unwrap_and_tag(:fragments)
    |> reduce({:build_struct, [Step]})

  defparsecp(
    :recipe,
    optional(metadata)
    |> repeat(
      lookahead_not(eos())
      |> choice([section, single_line_step, note, parsec(:empty_line), step])
    )
    |> eos()
    |> reduce({:build_recipe, []})
  )

  @doc """
  Parses a Cooklang recipe.

  ## Examples

      iex> CooklangParser.parse("Add @salt and @ground black pepper{1/2%tsp}.")
      {:ok,
       %CooklangParser.Recipe{
         sections: [
           %CooklangParser.Section{
             content: [
               %CooklangParser.Step{
                 fragments: [
                   "Add ",
                   %CooklangParser.Ingredient{name: "salt"},
                   " and ",
                   %CooklangParser.Ingredient{name: "ground black pepper", quantity: 0.5, unit: "tsp"},
                   "."
                 ]
               }
             ]
           }
         ]
       }}

      iex> {:ok, recipe} = CooklangParser.parse("Add @garlic{2-3%cloves}.")
      iex> [%CooklangParser.Section{content: [step]}] = recipe.sections
      iex> step.fragments
      [
        "Add ",
        %CooklangParser.Ingredient{
          name: "garlic",
          quantity: %CooklangParser.Range{start: 2, end: 3},
          unit: "cloves"
        },
        "."
      ]

      iex> {:ok, recipe} =
      ...>   CooklangParser.parse("Fry the @onion{1}(diced) in a #pan{} for ~{5%minutes}.")
      iex> [%CooklangParser.Section{content: [step]}] = recipe.sections
      iex> step.fragments
      [
        "Fry the ",
        %CooklangParser.Ingredient{name: "onion", quantity: 1, preparation: "diced"},
        " in a ",
        %CooklangParser.Cookware{name: "pan"},
        " for ",
        %CooklangParser.Timer{quantity: 5, unit: "minutes"},
        "."
      ]

      iex> {:ok, recipe} =
      ...>   CooklangParser.parse("---\\nservings: 2\\n---\\n= Sauce\\nSimmer.\\n\\n= Pasta\\nBoil.")
      iex> recipe.metadata
      %{"servings" => 2}
      iex> recipe.sections
      [
        %CooklangParser.Section{name: "Sauce", content: [%CooklangParser.Step{fragments: ["Simmer."]}]},
        %CooklangParser.Section{name: "Pasta", content: [%CooklangParser.Step{fragments: ["Boil."]}]}
      ]

      iex> {:ok, recipe} = CooklangParser.parse("Simmer. -- stir often", comments: true)
      iex> [%CooklangParser.Section{content: [step]}] = recipe.sections
      iex> step.fragments
      ["Simmer. ", %CooklangParser.Comment{text: "stir often"}]

      iex> CooklangParser.parse("---\\ntitle: [unclosed\\n---")
      {:error, "invalid YAML front matter: Unfinished flow collection"}

  ## Options

    * `:comments` - when `true`, keeps comments as `CooklangParser.Comment` structs.
      Defaults to `false`.
    * `:extensions` - a list of extensions to enable.
      Defaults to `[]`.
  """
  @spec parse(String.t(), keyword()) :: {:ok, Recipe.t()} | {:error, String.t()}
  def parse(source, opts \\ []) do
    opts = Keyword.validate!(opts, comments: false, extensions: [])

    case opts[:extensions] -- @extensions do
      [] -> :ok
      unknown -> raise ArgumentError, "unknown extensions: #{inspect(unknown)}"
    end

    case recipe(source, context: opts) do
      {:ok, [recipe], "", _context, _line, _offset} ->
        {:ok, recipe}

      {:error, reason, _rest, _context, _line, _offset} ->
        {:error, reason}
    end
  end

  defp filter_comment(rest, comment, %{comments: true} = context, _line, _offset),
    do: {rest, comment, context}

  defp filter_comment(rest, _comment, context, _line, _offset), do: {rest, [], context}

  defp merge_text([left, right | fragments]) when is_binary(left) and is_binary(right),
    do: merge_text([left <> right | fragments])

  defp merge_text([fragment | fragments]), do: [fragment | merge_text(fragments)]
  defp merge_text([]), do: []

  defp parse_yaml(rest, lines, context, _line, _offset) do
    yaml = lines |> Enum.reverse() |> Enum.join()

    case YamlElixir.read_from_string(yaml) do
      {:ok, metadata} when is_map(metadata) ->
        {rest, [metadata], context}

      {:ok, _other} ->
        {:error, "expected YAML front matter to be key-value pairs"}

      {:error, %YamlElixir.ParsingError{} = error} ->
        {:error, "invalid YAML front matter: #{error.message}"}
    end
  end

  defp build_section(rest, acc, context, _line, _offset) do
    {comments, name_parts} =
      acc |> Enum.reverse() |> Enum.split_with(&match?(%Comment{}, &1))

    name = name_parts |> Enum.join() |> String.trim()
    {rest, Enum.reverse([{:section, name} | comments]), context}
  end

  defp build_recipe([{:metadata, metadata} | items]),
    do: %Recipe{metadata: metadata, sections: group_sections(items)}

  defp build_recipe(items), do: %Recipe{sections: group_sections(items)}

  defp group_sections(items) do
    items
    |> Enum.chunk_while(%Section{}, &chunk_section/2, &{:cont, close_section(&1), nil})
    |> Enum.reject(&(&1 == %Section{}))
  end

  defp chunk_section({:section, name}, section),
    do: {:cont, close_section(section), %Section{name: name}}

  defp chunk_section(block, section),
    do: {:cont, %{section | content: [block | section.content]}}

  defp close_section(section), do: %{section | content: Enum.reverse(section.content)}

  defp build_struct(fields, module), do: struct!(module, fields)

  # The scaling lock is only recorded on ingredients
  defp build_unlocked(fields, module),
    do: fields |> Keyword.delete(:scaling_locked) |> build_struct(module)

  defp build_ingredient(fields) do
    ingredient = struct!(Ingredient, fields)

    case ingredient.name do
      # Cross reference to recipe as ingredient
      "./" <> path ->
        %{ingredient | name: Path.basename(path, ".cook"), reference: path}

      _name ->
        ingredient
    end
  end

  defp build_quantity(rest, [text], context, _line, _offset) do
    text = String.trim(text)

    quantity =
      Enum.find_value([&range_value/1, &number_value/1], text, fn parser ->
        case parser.(text) do
          {:ok, [value], "", _context, _line, _offset} -> value
          {:error, _reason, _rest, _context, _line, _offset} -> nil
        end
      end)

    {rest, [quantity], context}
  end

  defp build_range([first, last]), do: %CooklangParser.Range{start: first, end: last}

  defp build_fraction(rest, [denominator, numerator], context, _line, _offset),
    do: {rest, [numerator / denominator], context}

  defp build_fraction(rest, [denominator, numerator, whole], context, _line, _offset)
       when whole < 0,
       do: {rest, [whole - numerator / denominator], context}

  defp build_fraction(rest, [denominator, numerator, whole], context, _line, _offset),
    do: {rest, [whole + numerator / denominator], context}
end
