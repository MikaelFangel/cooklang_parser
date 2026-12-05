defmodule CooklangParserTest do
  use ExUnit.Case, async: true

  alias CooklangParser.{Cookware, Ingredient, Range, Recipe, Section, Step, Timer}

  doctest CooklangParser

  # Canonical parser tests from https://github.com/cooklang/spec/blob/main/tests/canonical.yaml
  @canonical_path Path.join([__DIR__, "fixtures", "canonical.yaml"])
  @external_resource @canonical_path

  @defaults %{
    "ingredient" => %{"quantity" => "some", "units" => ""},
    "cookware" => %{"quantity" => 1, "units" => ""},
    "timer" => %{"name" => "", "quantity" => "", "units" => ""}
  }

  @types %{Ingredient => "ingredient", Cookware => "cookware", Timer => "timer"}

  @skipped %{
    "testMetadataMultiwordKeyWithSpaces" => "conflicts with YAML front matter parsing",
    "testFractionsLike" => "leading zeros do not opt out of fraction parsing"
  }

  describe "canonical" do
    for {name, %{"source" => source, "result" => result}} <-
          YamlElixir.read_from_file!(@canonical_path)["tests"] do
      @source source
      @expected result

      if reason = @skipped[name], do: @tag(skip: reason)

      test name do
        assert parse(@source) == normalize_expected(@expected)
      end
    end
  end

  describe "scaling locks" do
    test "strips the equals prefix and marks a numeric quantity as locked" do
      assert ingredient("@salt{=1%tsp}") == %Ingredient{
               name: "salt",
               quantity: 1,
               unit: "tsp",
               scaling_locked: true
             }
    end

    test "supports locked ranges" do
      assert ingredient("@salt{=1-2%tsp}") == %Ingredient{
               name: "salt",
               quantity: %Range{start: 1, end: 2},
               unit: "tsp",
               scaling_locked: true
             }
    end

    test "locks an ingredient without a quantity" do
      assert ingredient("@salt{=}") == %Ingredient{name: "salt", scaling_locked: true}
      assert ingredient("@salt{ = }") == %Ingredient{name: "salt", scaling_locked: true}
    end

    test "locks a multi-word ingredient without a quantity" do
      assert ingredient("@sea salt{=}") == %Ingredient{name: "sea salt", scaling_locked: true}
    end

    test "supports locked text quantities" do
      assert ingredient("@salt{=a pinch}") == %Ingredient{
               name: "salt",
               quantity: "a pinch",
               scaling_locked: true
             }
    end

    test "drops the lock on cookware" do
      assert fragment("#pan{=1}") == %Cookware{name: "pan", quantity: 1}
      assert fragment("#pan{=}") == %Cookware{name: "pan"}
    end

    test "drops the lock on timers" do
      assert fragment("~{=5%min}") == %Timer{quantity: 5, unit: "min"}
      assert fragment("~eggs{=5%min}") == %Timer{name: "eggs", quantity: 5, unit: "min"}
    end

    test "leaves ordinary ingredients unlocked" do
      assert ingredient("@salt{1%tsp}") == %Ingredient{
               name: "salt",
               quantity: 1,
               unit: "tsp"
             }
    end
  end

  describe "ranges" do
    test "accepts an em dash as the separator" do
      assert quantity("@eggs{2—3}") == %Range{start: 2, end: 3}
    end

    test "keeps a reversed range as written" do
      assert quantity("@eggs{3-2}") == %Range{start: 3, end: 2}
    end

    test "parses ranges on cookware" do
      assert quantity("#pan{1-2}") == %Range{start: 1, end: 2}
    end

    test "keeps other dash characters as text" do
      for dash <- ["\u2212", "\u2010", "\u2012", "\u2015"] do
        assert quantity("@eggs{2#{dash}3}") == "2#{dash}3"
      end
    end

    test "raises on an unknown extension" do
      assert_raise ArgumentError, "unknown extensions: [:range_values]", fn ->
        CooklangParser.parse("@eggs{2-3}", extensions: [:range_values])
      end
    end

    test "raises on an unknown option" do
      assert_raise ArgumentError, ~r/unknown keys \[:extension\]/, fn ->
        CooklangParser.parse("@eggs{2-3}", extension: [])
      end
    end

    test "keeps signed ends as text" do
      assert quantity("@eggs{-1-2}") == "-1-2"
      assert quantity("@eggs{1--2}") == "1--2"
    end
  end

  defp quantity(source), do: ingredient(source).quantity

  defp ingredient(source), do: fragment(source)

  defp fragment(source) do
    {:ok, %Recipe{sections: [%Section{content: [%Step{fragments: [fragment]}]}]}} =
      CooklangParser.parse(source)

    fragment
  end

  defp parse(source) do
    {:ok, %Recipe{metadata: metadata, sections: sections}} = CooklangParser.parse(source)

    steps =
      for %Section{content: content} <- sections,
          %Step{fragments: fragments} <- content,
          do: normalize_step(fragments)

    %{"steps" => steps, "metadata" => metadata}
  end

  defp normalize_step(fragments), do: Enum.map(fragments, &normalize_fragment/1)

  defp normalize_fragment(text) when is_binary(text), do: %{"type" => "text", "value" => text}

  defp normalize_fragment(%module{} = fragment) when is_map_key(@types, module) do
    item =
      for {key, value} <- Map.from_struct(fragment),
          value != nil,
          into: %{"type" => @types[module]} do
        {canonical_key(key), canonical_value(value)}
      end

    with_defaults(item)
  end

  defp canonical_key(:unit), do: "units"
  defp canonical_key(key), do: Atom.to_string(key)

  defp canonical_value(%Range{start: first, end: last}),
    do: %{"start" => first, "end" => last}

  defp canonical_value(value), do: value

  defp normalize_expected(%{"steps" => steps, "metadata" => metadata}) do
    %{
      "steps" => Enum.map(steps, fn step -> Enum.map(step, &with_defaults/1) end),
      "metadata" => metadata
    }
  end

  defp with_defaults(%{"type" => type} = item) do
    item = Map.merge(Map.get(@defaults, type, %{}), item)

    item = if item["optional"] == false, do: Map.delete(item, "optional"), else: item

    if item["scaling_locked"] == false,
      do: Map.delete(item, "scaling_locked"),
      else: item
  end
end
