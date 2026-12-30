module Edit exposing
    ( Constraint
    , Edit(..)
    , EnumConst
    , Property
    , Relation(..)
    , SchemaName
    , encode
    , relationFromString
    , relationToString
    )

{-| Every change to a taxonomy is one Edit (design doc, Editing model). Edits travel to the
bridge as tagged JSON, the shapes core/src/taxonomy/edit.cljs lists; shared fixtures check
that this encoder produces them.

Schemas are named rather than numbered: the app reads names, and the core resolves them when
the edit runs. A const is a JSON value, so a number enumeration constant stays a number.

Compound is several edits as one: checked when all are made, and undone together.

-}

import Json.Encode as E


type alias SchemaName =
    String


type Relation
    = AllOf
    | OneOf
    | AnyOf
    | Properties


type alias Property =
    { prop : String
    , jsonType : String
    , isArray : Bool
    , format : Maybe String
    , pattern : Maybe String
    , uniqueItems : Bool
    , required : Bool
    }


type alias EnumConst =
    { field : String
    , const : E.Value
    , title : String
    , description : String
    }


type alias Constraint =
    { prop : String
    , format : Maybe String
    , pattern : Maybe String
    }


type Edit
    = CreateSchema { name : String, kind : String, references : List ( Relation, SchemaName ) }
    | RenameSchema SchemaName String
    | DeleteSchema SchemaName
    | SetDescription SchemaName String
    | SetUsageTips SchemaName String
    | SetDeprecated SchemaName Bool
    | AddReference { parent : SchemaName, relation : Relation, child : SchemaName }
    | RemoveReference { parent : SchemaName, relation : Relation, child : SchemaName }
    | SetRelation { parent : SchemaName, from : Relation, to : Relation }
    | UpsertItemTypeProperty SchemaName Property
    | RemoveItemTypeProperty SchemaName String
    | UpsertEnumConst SchemaName EnumConst
    | RemoveEnumConst SchemaName String E.Value
    | UpsertEnumConstProp SchemaName String E.Value Constraint
    | RemoveEnumConstProp SchemaName String E.Value String
    | Compound (List Edit)


relationToString : Relation -> String
relationToString relation =
    case relation of
        AllOf ->
            "allOf"

        OneOf ->
            "oneOf"

        AnyOf ->
            "anyOf"

        Properties ->
            "properties"


relationFromString : String -> Maybe Relation
relationFromString s =
    case s of
        "allOf" ->
            Just AllOf

        "oneOf" ->
            Just OneOf

        "anyOf" ->
            Just AnyOf

        "properties" ->
            Just Properties

        _ ->
            Nothing


tagged : String -> List ( String, E.Value ) -> E.Value
tagged tag fields =
    E.object (( "tag", E.string tag ) :: fields)


nullable : Maybe String -> E.Value
nullable =
    Maybe.map E.string >> Maybe.withDefault E.null


reference : { parent : SchemaName, relation : Relation, child : SchemaName } -> List ( String, E.Value )
reference r =
    [ ( "parent", E.string r.parent ), ( "relation", E.string (relationToString r.relation) ), ( "child", E.string r.child ) ]


encode : Edit -> E.Value
encode edit =
    case edit of
        CreateSchema c ->
            tagged "CreateSchema"
                [ ( "name", E.string c.name )
                , ( "kind", E.string c.kind )
                , ( "references"
                  , E.list
                        (\( relation, child ) -> E.object [ ( "relation", E.string (relationToString relation) ), ( "child", E.string child ) ])
                        c.references
                  )
                ]

        RenameSchema id name ->
            tagged "RenameSchema" [ ( "id", E.string id ), ( "name", E.string name ) ]

        DeleteSchema id ->
            tagged "DeleteSchema" [ ( "id", E.string id ) ]

        SetDescription id text ->
            tagged "SetDescription" [ ( "id", E.string id ), ( "text", E.string text ) ]

        SetUsageTips id text ->
            tagged "SetUsageTips" [ ( "id", E.string id ), ( "text", E.string text ) ]

        SetDeprecated id deprecated ->
            tagged "SetDeprecated" [ ( "id", E.string id ), ( "deprecated", E.bool deprecated ) ]

        AddReference r ->
            tagged "AddReference" (reference r)

        RemoveReference r ->
            tagged "RemoveReference" (reference r)

        SetRelation r ->
            tagged "SetRelation"
                [ ( "parent", E.string r.parent )
                , ( "from", E.string (relationToString r.from) )
                , ( "to", E.string (relationToString r.to) )
                ]

        UpsertItemTypeProperty id p ->
            tagged "UpsertItemTypeProperty"
                [ ( "id", E.string id )
                , ( "property"
                  , E.object
                        [ ( "prop", E.string p.prop )
                        , ( "json_type", E.string p.jsonType )
                        , ( "is_array", E.bool p.isArray )
                        , ( "format", nullable p.format )
                        , ( "pattern", nullable p.pattern )
                        , ( "unique_items", E.bool p.uniqueItems )
                        , ( "required", E.bool p.required )
                        ]
                  )
                ]

        RemoveItemTypeProperty id prop ->
            tagged "RemoveItemTypeProperty" [ ( "id", E.string id ), ( "prop", E.string prop ) ]

        UpsertEnumConst id o ->
            tagged "UpsertEnumConst"
                [ ( "id", E.string id )
                , ( "constant"
                  , E.object
                        [ ( "field", E.string o.field )
                        , ( "const", o.const )
                        , ( "title", E.string o.title )
                        , ( "description", E.string o.description )
                        ]
                  )
                ]

        RemoveEnumConst id field const ->
            tagged "RemoveEnumConst" [ ( "id", E.string id ), ( "field", E.string field ), ( "const", const ) ]

        UpsertEnumConstProp id field const c ->
            tagged "UpsertEnumConstProp"
                [ ( "id", E.string id )
                , ( "field", E.string field )
                , ( "const", const )
                , ( "constraint", E.object [ ( "prop", E.string c.prop ), ( "format", nullable c.format ), ( "pattern", nullable c.pattern ) ] )
                ]

        RemoveEnumConstProp id field const prop ->
            tagged "RemoveEnumConstProp" [ ( "id", E.string id ), ( "field", E.string field ), ( "const", const ), ( "prop", E.string prop ) ]

        Compound edits ->
            tagged "Compound" [ ( "edits", E.list encode edits ) ]
