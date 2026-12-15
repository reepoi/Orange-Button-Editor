module SearchTest exposing (suite)

{-| The search language round-trips through text and pills (design doc, Testing). -}

import Expect
import Fuzz exposing (Fuzzer)
import Search exposing (Filter(..))
import Test exposing (Test, describe, fuzz, fuzz2, test)


{-| A schema name: letters and digits, as the taxonomy's names are -}
name : Fuzzer String
name =
    Fuzz.map2 (\c rest -> String.fromChar c ++ rest)
        (Fuzz.oneOfValues (String.toList "ABCDEFGHIJKLMNOPQRSTUVWXYZ"))
        (Fuzz.map String.fromList (Fuzz.listOfLengthBetween 0 12 (Fuzz.oneOfValues (String.toList "abcdefghijklmnopqrstuvwxyzABCXYZ0189"))))


{-| A free-text word: anything without spaces that does not read as a filter -}
word : Fuzzer String
word =
    Fuzz.map String.fromList (Fuzz.listOfLengthBetween 1 8 (Fuzz.oneOfValues (String.toList "abcxyz019_%-.:*")))
        |> Fuzz.filter (\w -> not (Search.isFilter (List.head (Search.parse w) |> Maybe.withDefault (Text ""))))


filter : Fuzzer Filter
filter =
    Fuzz.oneOf
        [ Fuzz.map Kind (Fuzz.oneOfValues [ "element", "object", "array", "item_type" ])
        , Fuzz.map In name
        , Fuzz.map InDeep name
        , Fuzz.map Contains name
        , Fuzz.map ContainsDeep name
        , Fuzz.oneOfValues [ Root, Unused, Undescribed, Deprecated, Problems, Changed ]
        ]


box : Fuzzer Search.Box
box =
    Fuzz.map2 (\pills words -> { pills = pills, input = String.join " " words })
        (Fuzz.listOfLengthBetween 0 4 filter)
        (Fuzz.listOfLengthBetween 0 3 word)


suite : Test
suite =
    describe "Search"
        [ fuzz filter "a filter reads back from its text" <|
            \f -> Search.parse (Search.toText f) |> Expect.equal [ f ]
        , fuzz box "a box reads back from its query" <|
            \b -> Search.fromQuery (Search.toQuery b) |> Expect.equal b
        , fuzz2 box filter "typing a filter and a space makes it a pill, and the query keeps it" <|
            \b f ->
                let
                    after =
                        Search.typed b.pills (b.input ++ (if b.input == "" then "" else " ") ++ Search.toText f ++ " ")
                in
                Expect.all
                    [ \a -> a.pills |> Expect.equal (b.pills ++ [ f ])
                    , \a -> String.trim a.input |> Expect.equal b.input
                    , \a -> Search.parse (Search.toQuery a) |> List.sortBy Search.toText |> Expect.equal (Search.parse (Search.toQuery b) ++ [ f ] |> List.sortBy Search.toText)
                    ]
                    after
        , fuzz box "backspace in an empty input takes the last pill back as text" <|
            \b ->
                case Search.backspace { b | input = "" } of
                    Just a ->
                        Expect.all
                            [ \x -> Search.typed x.pills (x.input ++ " ") |> Expect.equal { b | input = "" }
                            , \x -> List.length x.pills |> Expect.equal (List.length b.pills - 1)
                            ]
                            a

                    Nothing ->
                        b.pills |> Expect.equal []
        , test "a word being typed stays text" <|
            \_ -> Search.typed [] "kind:elem" |> Expect.equal { pills = [], input = "kind:elem" }
        , test "free text stays where it is" <|
            \_ -> Search.typed [] "power kind:element ac" |> Expect.equal { pills = [ Kind "element" ], input = "power ac" }
        , test "completions: keys, then kinds" <|
            \_ ->
                Expect.all
                    [ \_ -> Search.completion "co" |> Expect.equal (Search.Offer [ ( "contains:", "schemas that contain one" ), ( "contains*:", "schemas that contain one, at any depth" ) ])
                    , \_ -> Search.completion "kind:e" |> Expect.equal (Search.Offer [ ( "kind:element", "" ) ])
                    , \_ -> Search.completion "in:Dev" |> Expect.equal (Search.Names "in:" "Dev")
                    , \_ -> Search.completion "Device" |> Expect.equal Search.NoCompletion
                    ]
                    ()
        , test "accepting a key waits for its value; accepting a value finishes the pill" <|
            \_ ->
                Expect.all
                    [ \_ -> Search.accept "power co" "contains:" |> Expect.equal "power contains:"
                    , \_ -> Search.accept "power contains:Dev" "contains:Device" |> Expect.equal "power contains:Device "
                    , \_ -> Search.typed [] (Search.accept "power contains:Dev" "contains:Device") |> Expect.equal { pills = [ Contains "Device" ], input = "power " }
                    ]
                    ()
        ]
