module Query exposing (Query(..), Search, encode)

{-| What the panels ask of an open file, by name: the core knows the tables and holds the SQL
(core/src/taxonomy/queries.cljs). Taxonomy has the rows each answers with.
-}

import Edit exposing (Relation, SchemaName)
import Json.Encode as E
import Search exposing (Filter(..))


type Query
    = -- limit rows after the last name loaded, "" for the first page
      ListPage { search : Search, after : String, limit : Int }
    | ListCount Search
    | Members SchemaName
      -- after is the later and name of the last page's last row, -1 and "" for the first page
    | Suggestions { parentKind : String, relation : Relation, schema : SchemaName, text : String, after : ( Int, String ), limit : Int }
    | Names { text : String, limit : Int }
    | Overview
    | Header SchemaName
    | References SchemaName
    | Primitives SchemaName
    | EnumConsts SchemaName
    | Users SchemaName


{-| A search of the list, with what it needs to know beyond the file: the schemas with
problems, and those changed since it was opened -}
type alias Search =
    { filters : List Filter
    , problems : List String
    , changed : List String
    }


encode : Query -> E.Value
encode query =
    case query of
        ListPage { search, after, limit } ->
            tagged "ListPage" [ filters search, ( "after", E.string after ), ( "limit", E.int limit ) ]

        ListCount search ->
            tagged "ListCount" [ filters search ]

        Members name ->
            about "Members" name

        Suggestions { parentKind, relation, schema, text, after, limit } ->
            tagged "Suggestions"
                [ ( "parentKind", E.string parentKind )
                , ( "relation", E.string (Edit.relationToString relation) )
                , ( "schema", E.string schema )
                , ( "text", E.string text )
                , ( "later", E.int (Tuple.first after) )
                , ( "after", E.string (Tuple.second after) )
                , ( "limit", E.int limit )
                ]

        Names { text, limit } ->
            tagged "Names" [ ( "text", E.string text ), ( "limit", E.int limit ) ]

        Overview ->
            tagged "Overview" []

        Header name ->
            about "Header" name

        References name ->
            about "References" name

        Primitives name ->
            about "Primitives" name

        EnumConsts name ->
            about "EnumConsts" name

        Users name ->
            about "Users" name


tagged : String -> List ( String, E.Value ) -> E.Value
tagged tag fields =
    E.object (( "tag", E.string tag ) :: fields)


about : String -> SchemaName -> E.Value
about tag name =
    tagged tag [ ( "schema", E.string name ) ]


filters : Search -> ( String, E.Value )
filters search =
    ( "filters", E.list (encodeFilter search) search.filters )


encodeFilter : Search -> Filter -> E.Value
encodeFilter search filter =
    case filter of
        Text text ->
            tagged "Text" [ ( "text", E.string text ) ]

        Kind kind ->
            tagged "Kind" [ ( "kind", E.string (kindName kind) ) ]

        In name ->
            about "In" name

        InDeep name ->
            about "InDeep" name

        Contains name ->
            about "Contains" name

        ContainsDeep name ->
            about "ContainsDeep" name

        Root ->
            tagged "Root" []

        Unused ->
            tagged "Unused" []

        Undescribed ->
            tagged "Undescribed" []

        Deprecated ->
            tagged "Deprecated" []

        Problems ->
            named search.problems

        Changed ->
            named search.changed


{-| The schemas of these names -}
named : List String -> E.Value
named names =
    tagged "Named" [ ( "names", E.list E.string names ) ]


{-| A kind as the taxonomy names it, from the ways people type it -}
kindName : String -> String
kindName kind =
    case kind of
        "itemtype" ->
            "item_type"

        "item-type" ->
            "item_type"

        _ ->
            kind
