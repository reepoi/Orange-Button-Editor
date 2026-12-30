module Search exposing
    ( Box
    , Completion(..)
    , Filter(..)
    , accept
    , backspace
    , completion
    , currentWord
    , fromQuery
    , isFilter
    , offerable
    , withoutPresent
    , parse
    , remove
    , toQuery
    , toText
    , typed
    )

{-| The search language of the left panel (design doc, Workspace UI, Left panel). Free text
matches names and descriptions; filters narrow further. Query sends a search to the core.
-}


type Filter
    = Text String
    | Kind String
    | In String
    | InDeep String
    | Contains String
    | ContainsDeep String
    | Root
    | Unused
    | Undescribed
    | Deprecated
    | Problems
    | Changed


parse : String -> List Filter
parse text =
    String.words text |> List.filter ((/=) "") |> List.map token


token : String -> Filter
token word =
    case String.indexes ":" word of
        i :: _ ->
            let
                key =
                    String.left i word

                value =
                    String.dropLeft (i + 1) word
            in
            if value == "" then
                Text word

            else
                case key of
                    "kind" ->
                        Kind value

                    "in" ->
                        In value

                    "in*" ->
                        InDeep value

                    "contains" ->
                        Contains value

                    "contains*" ->
                        ContainsDeep value

                    _ ->
                        Text word

        [] ->
            case word of
                "root" ->
                    Root

                "unused" ->
                    Unused

                "undescribed" ->
                    Undescribed

                "deprecated" ->
                    Deprecated

                "problems" ->
                    Problems

                "changed" ->
                    Changed

                _ ->
                    Text word


{-| A filter as the text it is typed as; `parse` reads it back -}
toText : Filter -> String
toText filter =
    case filter of
        Text t ->
            t

        Kind k ->
            "kind:" ++ k

        In n ->
            "in:" ++ n

        InDeep n ->
            "in*:" ++ n

        Contains n ->
            "contains:" ++ n

        ContainsDeep n ->
            "contains*:" ++ n

        Root ->
            "root"

        Unused ->
            "unused"

        Undescribed ->
            "undescribed"

        Deprecated ->
            "deprecated"

        Problems ->
            "problems"

        Changed ->
            "changed"


isFilter : Filter -> Bool
isFilter f =
    case f of
        Text _ ->
            False

        _ ->
            True



-- THE SEARCH BOX: filters as pills, then the text being typed


{-| The search box: finished filters shown as pills, and the text in the input. The URL
holds the text form, `toQuery`; filters narrow with AND, so their order does not matter. -}
type alias Box =
    { pills : List Filter
    , input : String
    }


{-| A query from the URL: every filter becomes a pill, the free text goes in the input -}
fromQuery : String -> Box
fromQuery q =
    let
        filters =
            parse q
    in
    { pills = List.filter isFilter filters
    , input = filters |> List.filter (not << isFilter) |> List.map toText |> String.join " "
    }


toQuery : Box -> String
toQuery box =
    (List.map toText box.pills ++ [ String.trim box.input ])
        |> List.filter ((/=) "")
        |> String.join " "


{-| The input changed: each filter finished by a space becomes a pill; free text, and the
word still being typed, stay text -}
typed : List Filter -> String -> Box
typed pills input =
    let
        words =
            String.split " " input

        -- the last piece is unfinished unless the input ends with a space (then it is "")
        finished =
            List.take (List.length words - 1) words

        unfinished =
            List.drop (List.length words - 1) words

        newPills =
            finished |> List.filter ((/=) "") |> List.map token |> List.filter isFilter

        keptWords =
            finished |> List.filter (\w -> w == "" || not (isFilter (token w)))
    in
    { pills = pills ++ newPills
    , input =
        if List.isEmpty newPills then
            input

        else
            String.join " " (keptWords ++ unfinished) |> String.trimLeft
    }


{-| Backspace in an empty input takes the last pill back into the input, to edit it -}
backspace : Box -> Maybe Box
backspace box =
    case ( box.input, List.reverse box.pills ) of
        ( "", last :: rest ) ->
            Just { pills = List.reverse rest, input = toText last }

        _ ->
            Nothing


remove : Int -> Box -> Box
remove i box =
    { box | pills = List.take i box.pills ++ List.drop (i + 1) box.pills }


{-| The word being typed: the input's last word, unless it ends with a space -}
currentWord : String -> String
currentWord input =
    if input == "" || String.endsWith " " input then
        ""

    else
        String.split " " input |> List.reverse |> List.head |> Maybe.withDefault ""


{-| What to offer for the word being typed: filter keys and flags, kinds, or schema names
(which need a query) -}
type Completion
    = Offer (List ( String, String ))
    | Names String String
    | NoCompletion


keys : List ( String, String )
keys =
    [ ( "kind:", "schemas of one kind" )
    , ( "in:", "what a schema contains" )
    , ( "in*:", "everything a schema contains, at any depth" )
    , ( "contains:", "schemas that contain one" )
    , ( "contains*:", "schemas that contain one, at any depth" )
    , ( "root", "objects and arrays nothing contains" )
    , ( "unused", "schemas nothing refers to" )
    , ( "undescribed", "schemas with no description" )
    , ( "deprecated", "deprecated schemas" )
    , ( "problems", "schemas that break a rule" )
    , ( "changed", "schemas changed since opening" )
    ]


completion : String -> Completion
completion word =
    case String.indexes ":" word of
        i :: _ ->
            let
                key =
                    String.left i word

                value =
                    String.dropLeft (i + 1) word
            in
            if key == "kind" then
                [ "any", "element", "object", "array", "item_type" ]
                    |> List.filter (\k -> String.startsWith (String.toLower value) k && k /= value)
                    |> List.map
                        (\k ->
                            ( "kind:" ++ k
                            , if k == "any" then
                                "every kind, item types included"

                              else
                                ""
                            )
                        )
                    |> Offer

            else if List.member key [ "in", "in*", "contains", "contains*" ] then
                Names (key ++ ":") value

            else
                NoCompletion

        [] ->
            if word == "" then
                NoCompletion

            else
                case List.filter (\( k, _ ) -> String.startsWith (String.toLower word) k && k /= word) keys of
                    [] ->
                        NoCompletion

                    found ->
                        Offer found


{-| The filter keys and flags an empty search box offers while it has the focus: all of them
but the kinds of pills already in it -}
offerable : List Filter -> List ( String, String )
offerable pills =
    withoutPresent pills keys


{-| Completions without the kinds of pills already in the box: kind: and every kind:… once
there is a kind: pill, root once there is a root pill -}
withoutPresent : List Filter -> List ( String, String ) -> List ( String, String )
withoutPresent pills offers =
    let
        present =
            List.map (toText >> keyOf) pills
    in
    List.filter (\( chosen, _ ) -> not (List.member (keyOf chosen) present)) offers


{-| A filter's key with its colon ("kind:"), or the flag itself ("root") -}
keyOf : String -> String
keyOf word =
    case String.indexes ":" word of
        i :: _ ->
            String.left (i + 1) word

        [] ->
            word


{-| The input with its word being typed replaced by the chosen completion. A key such as
`in:` waits for its value; anything else is finished, so it becomes a pill. -}
accept : String -> String -> String
accept input chosen =
    let
        before =
            String.dropRight (String.length (currentWord input)) input
    in
    before
        ++ chosen
        ++ (if String.endsWith ":" chosen then
                ""

            else
                " "
           )
