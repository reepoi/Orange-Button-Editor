module Search exposing
    ( Box
    , Compiled
    , Completion(..)
    , Filter(..)
    , Known
    , accept
    , backspace
    , compile
    , completion
    , currentWord
    , fromQuery
    , isFilter
    , like
    , likePrefix
    , offerable
    , withoutPresent
    , parse
    , remove
    , toQuery
    , toText
    , typed
    )

{-| The search language of the left panel (design doc, Workspace UI, Left panel). Free text
matches names and descriptions; filters narrow further. Each search compiles to the WHERE
clause of one SQL SELECT over `schema s`, with its parameters.
-}

import Json.Encode as E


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


type alias Compiled =
    { where_ : String
    , params : List E.Value
    }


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


escapeLike : String -> String
escapeLike text =
    text |> String.replace "\\" "\\\\" |> String.replace "%" "\\%" |> String.replace "_" "\\_"


{-| A LIKE pattern matching the text anywhere, with LIKE's own characters escaped -}
like : String -> E.Value
like text =
    E.string ("%" ++ escapeLike text ++ "%")


{-| A LIKE pattern matching text that starts with this -}
likePrefix : String -> E.Value
likePrefix text =
    E.string (escapeLike text ++ "%")


kindName : String -> String
kindName k =
    case k of
        "itemtype" ->
            "item_type"

        "item-type" ->
            "item_type"

        _ ->
            k


{-| Schemas the named one contains: its own references and those of everything it inherits
from, since lineage holds every schema as its own ancestor too -}
contained : String
contained =
    "SELECT r.child_id FROM schema_reference r JOIN lineage l ON l.ancestor_id = r.parent_id JOIN schema p ON p.id = l.id WHERE p.name = ?"


{-| What a search needs to know beyond the database: the schemas with problems, and those
changed since the workspace was opened -}
type alias Known =
    { problems : List String
    , changed : List String
    }


{-| Names as JSON text, for json_each: SQLite binds only text, numbers and blobs -}
jsonText : List String -> E.Value
jsonText names =
    E.string (E.encode 0 (E.list E.string names))


clause : Known -> Filter -> ( String, List E.Value )
clause known filter =
    case filter of
        Text t ->
            ( "(s.name LIKE ? ESCAPE '\\' OR s.description LIKE ? ESCAPE '\\')", [ like t, like t ] )

        Kind "any" ->
            ( "", [] )

        Kind k ->
            ( "s.kind = ?", [ E.string (kindName k) ] )

        In p ->
            ( "s.id IN (" ++ contained ++ ")", [ E.string p ] )

        InDeep p ->
            ( "s.id IN (WITH RECURSIVE d(id) AS (SELECT id FROM schema WHERE name = ? UNION SELECT r.child_id FROM schema_reference r JOIN lineage l ON l.ancestor_id = r.parent_id JOIN d ON l.id = d.id) SELECT id FROM d) AND s.name <> ?"
            , [ E.string p, E.string p ]
            )

        Contains c ->
            ( "s.id IN (SELECT r.parent_id FROM schema_reference r JOIN schema c ON c.id = r.child_id WHERE c.name = ?)", [ E.string c ] )

        ContainsDeep c ->
            ( "s.id IN (WITH RECURSIVE u(id) AS (SELECT id FROM schema WHERE name = ? UNION SELECT r.parent_id FROM schema_reference r JOIN u ON r.child_id = u.id) SELECT id FROM u) AND s.name <> ?"
            , [ E.string c, E.string c ]
            )

        Root ->
            ( "s.kind IN ('object', 'array') AND NOT EXISTS (SELECT 1 FROM schema_reference r WHERE r.child_id = s.id)", [] )

        Unused ->
            ( "NOT EXISTS (SELECT 1 FROM schema_reference r WHERE r.child_id = s.id)", [] )

        Undescribed ->
            ( "s.description = ''", [] )

        Deprecated ->
            ( "s.deprecated = 1", [] )

        Problems ->
            ( "s.name IN (SELECT value FROM json_each(?))", [ jsonText known.problems ] )

        Changed ->
            ( "s.name IN (SELECT value FROM json_each(?))", [ jsonText known.changed ] )


{-| Item types are hidden unless the search asks for a kind or lists what a schema contains
or is contained by, so drilling into an element shows its item types -}
showsItemTypes : List Filter -> Bool
showsItemTypes =
    List.any
        (\f ->
            case f of
                Kind _ ->
                    True

                In _ ->
                    True

                InDeep _ ->
                    True

                Contains _ ->
                    True

                ContainsDeep _ ->
                    True

                _ ->
                    False
        )


compile : Known -> List Filter -> Compiled
compile known filters =
    let
        parts =
            List.map (clause known) filters
                ++ (if showsItemTypes filters then [] else [ ( "s.kind <> 'item_type'", [] ) ])
                |> List.filter (\( sql, _ ) -> sql /= "")
    in
    { where_ =
        if List.isEmpty parts then
            "1"

        else
            String.join " AND " (List.map Tuple.first parts)
    , params = List.concatMap Tuple.second parts
    }
