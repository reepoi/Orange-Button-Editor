module Search exposing (Compiled, Filter(..), Known, compile, like, likePrefix, parse)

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
    | Problems
    | Changed


type alias Compiled =
    { where_ : String
    , params : List E.Value
    }


parse : String -> List Filter
parse text =
    String.words text |> List.map token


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

                "problems" ->
                    Problems

                "changed" ->
                    Changed

                _ ->
                    Text word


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
