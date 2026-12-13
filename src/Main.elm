module Main exposing (main)

{-| The editor: workspaces, each with a list of schemas on the left and the selected
schema on the right (design doc, Workspace UI). This first version reads; editing comes
next.
-}

import Browser
import Browser.Navigation as Nav
import Dict exposing (Dict)
import Element exposing (..)
import Element.Background as Background
import Element.Border as Border
import Element.Events as Events
import Element.Font as Font
import Element.Input as Input
import File exposing (File)
import File.Select
import Html.Attributes
import Html.Events
import Json.Decode as D
import Json.Encode as E
import Ports
import Random
import Route exposing (Params, Route(..), Source(..), Tab(..))
import Search
import Set exposing (Set)
import Task
import Taxonomy as T
import Url exposing (Url)


main : Program () Model Msg
main =
    Browser.application
        { init = init
        , view = view
        , update = update
        , subscriptions = \_ -> Ports.fromBridge FromBridge
        , onUrlRequest = UrlRequested
        , onUrlChange = UrlChanged
        }



-- MODEL


type alias Workspace =
    { source : Source
    , title : String
    , problems : Dict String (List T.Problem)
    }


{-| What a pending request is for. A response whose request is no longer pending (the user
moved on) is dropped, so a late answer never overwrites the current view.
-}
type Purpose
    = POpen Source String
    | PListCount
    | PListPage
    | PHeader
    | PReferences
    | PPrimitives
    | POptions
    | PUsers String
    | PExample
    | PDeliver String


type alias Crumb =
    { label : String
    , q : String
    , selected : Maybe String
    }


type alias ListState =
    { rows : List T.ListRow
    , count : Maybe Int
    , loading : Bool
    , compiled : Search.Compiled
    , error : Maybe String
    }


type alias Detail =
    { header : Maybe T.Header
    , missing : Bool
    , references : List T.Reference
    , primitives : List T.Primitive
    , options : List T.Option
    }


type alias UsedByState =
    { root : Maybe String
    , users : Dict String (List T.User)
    , open : Set String
    }


type alias ExampleState =
    { for : Maybe ( String, Int, Int )
    , depth : Int
    , value : Maybe T.Json
    , collapsed : Dict (List String) String
    , error : Maybe String
    }


type alias Model =
    { key : Nav.Key
    , route : Route
    , workspaces : Dict String Workspace
    , nextId : Int
    , pending : Dict Int Purpose
    , nextLocal : Int
    , status : Maybe String
    , error : Maybe String
    , searchText : String
    , showSql : Bool
    , trail : List Crumb
    , list : ListState
    , detail : Detail
    , usedBy : UsedByState
    , example : ExampleState
    }


emptyList : ListState
emptyList =
    { rows = [], count = Nothing, loading = False, compiled = { where_ = "1", params = [] }, error = Nothing }


emptyDetail : Detail
emptyDetail =
    { header = Nothing, missing = False, references = [], primitives = [], options = [] }


emptyUsedBy : UsedByState
emptyUsedBy =
    { root = Nothing, users = Dict.empty, open = Set.empty }


emptyExample : ExampleState
emptyExample =
    { for = Nothing, depth = 2, value = Nothing, collapsed = Dict.empty, error = Nothing }


defaultParams : Params
defaultParams =
    { q = "", selected = Nothing, tab = Details, seed = 1 }


init : () -> Url -> Nav.Key -> ( Model, Cmd Msg )
init _ url key =
    sync Nothing
        { key = key
        , route = Route.fromUrl url
        , workspaces = Dict.empty
        , nextId = 1
        , pending = Dict.empty
        , nextLocal = 1
        , status = Nothing
        , error = Nothing
        , searchText = ""
        , showSql = False
        , trail = []
        , list = emptyList
        , detail = emptyDetail
        , usedBy = emptyUsedBy
        , example = emptyExample
        }



-- REQUESTS


send : Purpose -> List ( String, E.Value ) -> Model -> ( Model, Cmd Msg )
send purpose fields model =
    ( { model | nextId = model.nextId + 1, pending = Dict.insert model.nextId purpose model.pending }
    , Ports.toBridge (E.object (( "id", E.int model.nextId ) :: fields))
    )


query : Purpose -> String -> String -> List E.Value -> Model -> ( Model, Cmd Msg )
query purpose db sql params =
    send purpose
        [ ( "tag", E.string "Query" )
        , ( "db", E.string db )
        , ( "sql", E.string sql )
        , ( "params", E.list identity params )
        ]


dropPending : (Purpose -> Bool) -> Model -> Model
dropPending drop model =
    { model | pending = Dict.filter (\_ p -> not (drop p)) model.pending }


andThen : (Model -> ( Model, Cmd Msg )) -> ( Model, Cmd Msg ) -> ( Model, Cmd Msg )
andThen f ( model, cmd ) =
    let
        ( next, cmd2 ) =
            f model
    in
    ( next, Cmd.batch [ cmd, cmd2 ] )


currentDb : Model -> Maybe String
currentDb model =
    case model.route of
        InWorkspace source _ ->
            Just (Route.dbName source)

        _ ->
            Nothing


currentParams : Model -> Maybe Params
currentParams model =
    case model.route of
        InWorkspace _ p ->
            Just p

        _ ->
            Nothing


currentWorkspace : Model -> Maybe Workspace
currentWorkspace model =
    currentDb model |> Maybe.andThen (\db -> Dict.get db model.workspaces)


isOpening : Model -> Bool
isOpening model =
    Dict.values model.pending
        |> List.any
            (\p ->
                case p of
                    POpen _ _ ->
                        True

                    _ ->
                        False
            )


openSource : Source -> String -> E.Value -> Model -> ( Model, Cmd Msg )
openSource source title sourceValue model =
    send (POpen source title)
        [ ( "tag", E.string "Open" ), ( "db", E.string (Route.dbName source) ), ( "source", sourceValue ) ]
        { model | status = Just ("Importing " ++ title ++ "…"), error = Nothing }


loadList : String -> String -> Model -> ( Model, Cmd Msg )
loadList db q model =
    let
        problemNames =
            Dict.get db model.workspaces |> Maybe.map (.problems >> Dict.keys) |> Maybe.withDefault []

        compiled =
            Search.compile problemNames (Search.parse q)

        cleared =
            dropPending (\p -> p == PListPage || p == PListCount) model
    in
    ( { cleared | list = { emptyList | loading = True, compiled = compiled } }, Cmd.none )
        |> andThen (query PListCount db (T.countSql compiled.where_) compiled.params)
        |> andThen (query PListPage db (T.pageSql compiled.where_) (compiled.params ++ [ E.string "" ]))


loadMore : Model -> ( Model, Cmd Msg )
loadMore model =
    case ( currentDb model, List.reverse model.list.rows ) of
        ( Just db, last :: _ ) ->
            if model.list.loading || Just (List.length model.list.rows) == model.list.count then
                ( model, Cmd.none )

            else
                let
                    list =
                        model.list
                in
                query PListPage db (T.pageSql list.compiled.where_) (list.compiled.params ++ [ E.string last.name ])
                    { model | list = { list | loading = True } }

        _ ->
            ( model, Cmd.none )


loadDetail : String -> Maybe String -> Model -> ( Model, Cmd Msg )
loadDetail db selected model =
    let
        cleared =
            { model | detail = emptyDetail, usedBy = emptyUsedBy, example = emptyExample }
                |> dropPending
                    (\p ->
                        case p of
                            PHeader ->
                                True

                            PReferences ->
                                True

                            PPrimitives ->
                                True

                            POptions ->
                                True

                            PUsers _ ->
                                True

                            PExample ->
                                True

                            _ ->
                                False
                    )
    in
    case selected of
        Nothing ->
            ( cleared, Cmd.none )

        Just name ->
            ( cleared, Cmd.none )
                |> andThen (query PHeader db T.headerSql [ E.string name ])
                |> andThen (query PReferences db T.referencesSql [ E.string name ])
                |> andThen (query PPrimitives db T.primitivesSql [ E.string name ])
                |> andThen (query POptions db T.optionsSql [ E.string name ])


loadTab : String -> Params -> Model -> ( Model, Cmd Msg )
loadTab db p model =
    case ( p.tab, p.selected ) of
        ( Example, Just name ) ->
            if model.example.for == Just ( name, p.seed, model.example.depth ) then
                ( model, Cmd.none )

            else
                loadExample db name p.seed model

        ( UsedBy, Just name ) ->
            if model.usedBy.root == Just name then
                ( model, Cmd.none )

            else
                query (PUsers name) db T.usersSql [ E.string name ]
                    { model | usedBy = { emptyUsedBy | root = Just name } }

        _ ->
            ( model, Cmd.none )


loadExample : String -> String -> Int -> Model -> ( Model, Cmd Msg )
loadExample db name seed model =
    let
        example =
            model.example
    in
    send PExample
        [ ( "tag", E.string "Example" )
        , ( "db", E.string db )
        , ( "schema", E.string name )
        , ( "seed", E.int seed )
        , ( "depth", E.int example.depth )
        ]
        (dropPending ((==) PExample) { model | example = { example | for = Just ( name, seed, example.depth ), error = Nothing } })


{-| Brings the loaded data in line with the route, loading only what changed -}
sync : Maybe Route -> Model -> ( Model, Cmd Msg )
sync old model =
    case model.route of
        InWorkspace source p ->
            let
                db =
                    Route.dbName source

                oldP =
                    case old of
                        Just (InWorkspace s2 p2) ->
                            if s2 == source then
                                Just p2

                            else
                                Nothing

                        _ ->
                            Nothing
            in
            if not (Dict.member db model.workspaces) then
                case source of
                    Bundled ->
                        if isOpening model then
                            ( model, Cmd.none )

                        else
                            openSource Bundled "Master-OB-OpenAPI.yaml" (E.object [ ( "kind", E.string "bundled" ) ]) model

                    Local _ ->
                        ( { model | error = Just "That file was opened before the page reloaded, or in another browser tab. Open it again." }
                        , Nav.replaceUrl model.key "/"
                        )

            else
                ( if oldP == Nothing then
                    { model | trail = [] }

                  else
                    -- back to a step of the trail (the back button): the trail ends before it
                    { model | trail = takeWhile (\c -> c.q /= p.q || c.selected /= p.selected) model.trail }
                , Cmd.none
                )
                    |> andThen
                        (\m ->
                            if Maybe.map .q oldP /= Just p.q then
                                loadList db p.q { m | searchText = p.q }

                            else
                                ( m, Cmd.none )
                        )
                    |> andThen
                        (\m ->
                            if Maybe.map .selected oldP /= Just p.selected then
                                loadDetail db p.selected m

                            else
                                ( m, Cmd.none )
                        )
                    |> andThen (loadTab db p)

        _ ->
            ( model, Cmd.none )


{-| Changes the URL's parameters; the URL change then loads what is needed -}
setParams : Bool -> (Params -> Params) -> Model -> ( Model, Cmd Msg )
setParams push f model =
    case model.route of
        InWorkspace source p ->
            ( model
            , (if push then
                Nav.pushUrl

               else
                Nav.replaceUrl
              )
                model.key
                (Route.toString (InWorkspace source (f p)))
            )

        _ ->
            ( model, Cmd.none )



-- UPDATE


type alias Scroll =
    { top : Float, height : Float, client : Float }


type Msg
    = UrlRequested Browser.UrlRequest
    | UrlChanged Url
    | FromBridge D.Value
    | OpenBundled
    | PickFile
    | FilePicked File
    | FileRead String String
    | SearchChanged String
    | ToggleSql
    | ListScrolled Scroll
    | Select String
    | Drill String String
    | GoCrumb Int
    | SetTab Tab
    | ToggleUsers String
    | OpenLevel
    | Shuffle
    | NewSeed Int
    | Deliver String
    | ExportYaml
    | DismissError


update : Msg -> Model -> ( Model, Cmd Msg )
update msg model =
    case msg of
        UrlRequested (Browser.Internal url) ->
            ( model, Nav.pushUrl model.key (Url.toString url) )

        UrlRequested (Browser.External href) ->
            ( model, Nav.load href )

        UrlChanged url ->
            sync (Just model.route) { model | route = Route.fromUrl url }

        FromBridge value ->
            case D.decodeValue (D.map2 Tuple.pair (D.field "id" D.int) (D.field "tag" D.string)) value of
                Ok ( id, tag ) ->
                    case Dict.get id model.pending of
                        Just purpose ->
                            respond purpose tag value { model | pending = Dict.remove id model.pending }

                        Nothing ->
                            ( model, Cmd.none )

                Err _ ->
                    ( model, Cmd.none )

        OpenBundled ->
            if Dict.member "bundled" model.workspaces then
                ( model, Nav.pushUrl model.key (Route.toString (InWorkspace Bundled defaultParams)) )

            else
                openSource Bundled "Master-OB-OpenAPI.yaml" (E.object [ ( "kind", E.string "bundled" ) ]) model

        PickFile ->
            ( model, File.Select.file [ ".yaml", ".yml", "application/yaml", "text/yaml" ] FilePicked )

        FilePicked file ->
            ( model, Task.perform (FileRead (File.name file)) (File.toString file) )

        FileRead name text ->
            openSource (Local model.nextLocal)
                (name ++ " (local)")
                (E.object [ ( "kind", E.string "text" ), ( "text", E.string text ) ])
                { model | nextLocal = model.nextLocal + 1 }

        SearchChanged text ->
            setParams False (\p -> { p | q = text }) { model | searchText = text, trail = [] }

        ToggleSql ->
            ( { model | showSql = not model.showSql }, Cmd.none )

        ListScrolled s ->
            if s.top + s.client >= s.height - 300 then
                loadMore model

            else
                ( model, Cmd.none )

        Select name ->
            setParams True (\p -> { p | selected = Just name }) model

        Drill q name ->
            case currentParams model of
                Just p ->
                    setParams True
                        (\p2 -> { p2 | q = q, selected = Just name })
                        { model
                            | trail =
                                model.trail
                                    ++ [ { label = Maybe.withDefault (searchLabel p.q) p.selected, q = p.q, selected = p.selected } ]
                        }

                Nothing ->
                    ( model, Cmd.none )

        GoCrumb i ->
            case List.drop i model.trail of
                crumb :: _ ->
                    setParams True (\p -> { p | q = crumb.q, selected = crumb.selected }) { model | trail = List.take i model.trail }

                [] ->
                    ( model, Cmd.none )

        SetTab tab ->
            setParams False (\p -> { p | tab = tab }) model

        ToggleUsers name ->
            let
                usedBy =
                    model.usedBy
            in
            if Set.member name usedBy.open then
                ( { model | usedBy = { usedBy | open = Set.remove name usedBy.open } }, Cmd.none )

            else
                let
                    opened =
                        { model | usedBy = { usedBy | open = Set.insert name usedBy.open } }
                in
                case ( Dict.member name usedBy.users, currentDb model ) of
                    ( False, Just db ) ->
                        query (PUsers name) db T.usersSql [ E.string name ] opened

                    _ ->
                        ( opened, Cmd.none )

        OpenLevel ->
            case ( currentDb model, currentParams model ) of
                ( Just db, Just p ) ->
                    case p.selected of
                        Just name ->
                            let
                                example =
                                    model.example
                            in
                            loadExample db name p.seed { model | example = { example | depth = example.depth + 1 } }

                        Nothing ->
                            ( model, Cmd.none )

                _ ->
                    ( model, Cmd.none )

        Shuffle ->
            ( model, Random.generate NewSeed (Random.int 2 999999) )

        NewSeed seed ->
            setParams False (\p -> { p | seed = seed }) model

        Deliver how ->
            case ( currentDb model, currentParams model ) of
                ( Just db, Just { selected, seed } ) ->
                    case selected of
                        Just name ->
                            send (PDeliver how)
                                [ ( "tag", E.string "Example" )
                                , ( "db", E.string db )
                                , ( "schema", E.string name )
                                , ( "seed", E.int seed )
                                , ( "depth", E.null )
                                , ( "deliver", E.string how )
                                ]
                                { model | status = Just "Generating the whole example…" }

                        Nothing ->
                            ( model, Cmd.none )

                _ ->
                    ( model, Cmd.none )

        ExportYaml ->
            case currentDb model of
                Just db ->
                    send (PDeliver "export")
                        [ ( "tag", E.string "Export" ), ( "db", E.string db ), ( "deliver", E.string "download" ) ]
                        model

                Nothing ->
                    ( model, Cmd.none )

        DismissError ->
            ( { model | error = Nothing }, Cmd.none )


takeWhile : (a -> Bool) -> List a -> List a
takeWhile keep xs =
    case xs of
        x :: rest ->
            if keep x then
                x :: takeWhile keep rest

            else
                []

        [] ->
            []


searchLabel : String -> String
searchLabel q =
    if q == "" then
        "All schemas"

    else
        q


rowsOf : D.Decoder a -> D.Value -> List a
rowsOf decoder value =
    D.decodeValue (D.field "rows" (D.list decoder)) value |> Result.withDefault []


respond : Purpose -> String -> D.Value -> Model -> ( Model, Cmd Msg )
respond purpose tag value model =
    if tag == "Failed" then
        let
            err =
                D.decodeValue (D.field "error" D.string) value |> Result.withDefault "The request failed"
        in
        case purpose of
            POpen _ title ->
                ( { model | status = Nothing, error = Just ("Could not open " ++ title ++ ": " ++ err) }, Cmd.none )

            PListPage ->
                let
                    list =
                        model.list
                in
                ( { model | list = { list | loading = False, error = Just err } }, Cmd.none )

            PListCount ->
                let
                    list =
                        model.list
                in
                ( { model | list = { list | error = Just err } }, Cmd.none )

            PExample ->
                let
                    example =
                        model.example
                in
                ( { model | example = { example | error = Just err } }, Cmd.none )

            _ ->
                ( { model | status = Nothing, error = Just err }, Cmd.none )

    else
        case purpose of
            POpen source title ->
                let
                    problems =
                        D.decodeValue (D.field "problems" (D.list T.problemDecoder)) value |> Result.withDefault []

                    byName =
                        List.foldr (\p -> Dict.update p.name (\v -> Just (p :: Maybe.withDefault [] v))) Dict.empty problems

                    opened =
                        { model
                            | status = Nothing
                            , workspaces = Dict.insert (Route.dbName source) { source = source, title = title, problems = byName } model.workspaces
                        }
                in
                case model.route of
                    InWorkspace s _ ->
                        if s == source then
                            sync Nothing opened

                        else
                            ( opened, Nav.pushUrl model.key (Route.toString (InWorkspace source defaultParams)) )

                    _ ->
                        ( opened, Nav.pushUrl model.key (Route.toString (InWorkspace source defaultParams)) )

            PListCount ->
                let
                    list =
                        model.list
                in
                ( { model | list = { list | count = rowsOf (D.field "n" D.int) value |> List.head } }, Cmd.none )

            PListPage ->
                let
                    list =
                        model.list
                in
                ( { model | list = { list | rows = list.rows ++ rowsOf T.listRowDecoder value, loading = False } }, Cmd.none )

            PHeader ->
                let
                    detail =
                        model.detail

                    header =
                        rowsOf T.headerDecoder value |> List.head
                in
                ( { model | detail = { detail | header = header, missing = header == Nothing } }, Cmd.none )

            PReferences ->
                let
                    detail =
                        model.detail
                in
                ( { model | detail = { detail | references = rowsOf T.referenceDecoder value } }, Cmd.none )

            PPrimitives ->
                let
                    detail =
                        model.detail
                in
                ( { model | detail = { detail | primitives = rowsOf T.primitiveDecoder value } }, Cmd.none )

            POptions ->
                let
                    detail =
                        model.detail
                in
                ( { model | detail = { detail | options = rowsOf T.optionDecoder value } }, Cmd.none )

            PUsers name ->
                let
                    usedBy =
                        model.usedBy
                in
                ( { model | usedBy = { usedBy | users = Dict.insert name (rowsOf T.userDecoder value) usedBy.users } }, Cmd.none )

            PExample ->
                let
                    example =
                        model.example

                    path =
                        D.list (D.oneOf [ D.string, D.map String.fromInt D.int ])

                    collapsed =
                        D.decodeValue (D.field "collapsed" (D.list (D.map2 Tuple.pair (D.field "path" path) (D.field "schema" D.string)))) value
                            |> Result.withDefault []
                in
                ( { model
                    | example =
                        { example
                            | value = D.decodeValue (D.field "value" T.jsonDecoder) value |> Result.toMaybe
                            , collapsed = Dict.fromList collapsed
                        }
                  }
                , Cmd.none
                )

            PDeliver how ->
                ( { model
                    | status =
                        Just
                            (case how of
                                "copy" ->
                                    "Copied the whole example."

                                "download" ->
                                    "Downloaded the whole example."

                                _ ->
                                    "Exported the taxonomy."
                            )
                  }
                , Cmd.none
                )



-- VIEW


orange : Color
orange =
    rgb255 222 110 20


grey : Color
grey =
    rgb255 110 110 110


line : Color
line =
    rgb255 225 225 225


kindColor : String -> Color
kindColor kind =
    case kind of
        "element" ->
            rgb255 46 125 50

        "object" ->
            rgb255 21 101 192

        "array" ->
            rgb255 123 31 162

        _ ->
            rgb255 120 120 120


kindLabel : String -> String
kindLabel kind =
    if kind == "item_type" then
        "item type"

    else
        kind


relationLabel : String -> String
relationLabel relation =
    case relation of
        "properties" ->
            "Members"

        "items" ->
            "Array of"

        "allOf" ->
            "All of"

        "oneOf" ->
            "One of"

        "anyOf" ->
            "Any of"

        _ ->
            relation


minHeightZero : Attribute msg
minHeightZero =
    htmlAttribute (Html.Attributes.style "min-height" "0")


view : Model -> Browser.Document Msg
view model =
    { title =
        case currentWorkspace model of
            Just ws ->
                (currentParams model |> Maybe.andThen .selected |> Maybe.map (\s -> s ++ " · ") |> Maybe.withDefault "") ++ ws.title

            Nothing ->
                "Orange Button Taxonomy Editor"
    , body =
        [ layout [ height fill, Font.size 14, Font.family [ Font.typeface "system-ui", Font.sansSerif ] ]
            (column [ width fill, height fill, minHeightZero ]
                [ topBar model
                , notices model
                , case ( model.route, currentWorkspace model ) of
                    ( InWorkspace _ p, Just ws ) ->
                        workspaceView model ws p

                    ( InWorkspace _ _, Nothing ) ->
                        el [ padding 24, Font.color grey ] (text (Maybe.withDefault "" model.status))

                    _ ->
                        home model
                ]
            )
        ]
    }


button : List (Attribute Msg) -> Msg -> String -> Element Msg
button attrs msg label =
    Input.button
        ([ paddingXY 10 5, Border.rounded 4, Border.width 1, Border.color line, mouseOver [ Background.color (rgb255 245 245 245) ] ] ++ attrs)
        { onPress = Just msg, label = text label }


topBar : Model -> Element Msg
topBar model =
    row [ width fill, paddingXY 16 10, spacing 16, Border.widthEach { bottom = 1, top = 0, left = 0, right = 0 }, Border.color line ]
        ([ link [ Font.bold, Font.color orange ] { url = "/", label = text "Orange Button Taxonomy Editor" } ]
            ++ (Dict.values model.workspaces
                    |> List.map
                        (\ws ->
                            let
                                active =
                                    currentDb model == Just (Route.dbName ws.source)
                            in
                            link
                                [ paddingXY 10 5
                                , Border.rounded 4
                                , Background.color
                                    (if active then
                                        rgb255 253 236 220

                                     else
                                        rgb255 255 255 255
                                    )
                                ]
                                { url = Route.toString (InWorkspace ws.source defaultParams), label = text ws.title }
                        )
               )
            ++ [ el [ width fill ] none
               , button [] PickFile "Open a file…"
               ]
            ++ (case currentWorkspace model of
                    Just _ ->
                        [ button [] ExportYaml "Export YAML" ]

                    Nothing ->
                        []
               )
        )


notices : Model -> Element Msg
notices model =
    column [ width fill ]
        [ case model.error of
            Just err ->
                row [ width fill, paddingXY 16 8, spacing 12, Background.color (rgb255 253 230 230) ]
                    [ paragraph [] [ text err ], button [] DismissError "Dismiss" ]

            Nothing ->
                none
        , case ( model.status, model.route ) of
            ( Just status, InWorkspace _ _ ) ->
                el [ paddingXY 16 6, Font.color grey ] (text status)

            _ ->
                none
        ]


home : Model -> Element Msg
home model =
    column [ centerX, paddingXY 24 60, spacing 20, width (fill |> maximum 640) ]
        [ el [ Font.size 26, Font.bold ] (text "Orange Button Taxonomy Editor")
        , paragraph [ Font.color grey ]
            [ text "Browse and edit the Orange Button taxonomy. Open the taxonomy that comes with the editor, or a taxonomy file of your own. Everything stays in this browser tab." ]
        , row [ spacing 12 ]
            [ button [ Background.color orange, Font.color (rgb 1 1 1), Border.color orange ] OpenBundled "Open Master-OB-OpenAPI.yaml"
            , button [] PickFile "Open a file…"
            ]
        , el [ Font.color grey ] (text (Maybe.withDefault "" model.status))
        ]


workspaceView : Model -> Workspace -> Params -> Element Msg
workspaceView model ws p =
    row [ width fill, height fill, minHeightZero, clip ]
        [ leftPanel model ws p
        , rightPanel model ws p
        ]



-- Left panel


leftPanel : Model -> Workspace -> Params -> Element Msg
leftPanel model ws p =
    column
        [ width (px 380)
        , height fill
        , minHeightZero
        , Border.widthEach { right = 1, left = 0, top = 0, bottom = 0 }
        , Border.color line
        ]
        [ column [ width fill, padding 12, spacing 8 ]
            [ Input.text [ paddingXY 10 8, htmlAttribute (Html.Attributes.id "search") ]
                { onChange = SearchChanged
                , text = model.searchText
                , placeholder = Just (Input.placeholder [] (text "Search, or kind:element in:Device contains:Value…"))
                , label = Input.labelHidden "Search"
                }
            , crumbs model
            , row [ width fill, Font.color grey, Font.size 12 ]
                [ text
                    (case model.list.count of
                        Just n ->
                            String.fromInt n
                                ++ (if n == 1 then
                                        " schema"

                                    else
                                        " schemas"
                                   )

                        Nothing ->
                            "…"
                    )
                , el [ alignRight, pointer, Events.onClick ToggleSql, Font.underline ]
                    (text
                        (if model.showSql then
                            "Hide SQL"

                         else
                            "SQL"
                        )
                    )
                ]
            , if model.showSql then
                paragraph [ Font.family [ Font.monospace ], Font.size 11, Font.color grey ]
                    [ text ("SELECT s.name FROM schema s WHERE " ++ model.list.compiled.where_ ++ " ORDER BY s.name")
                    , text ("  params: " ++ E.encode 0 (E.list identity model.list.compiled.params))
                    ]

              else
                none
            , case model.list.error of
                Just err ->
                    paragraph [ Font.color (rgb255 180 30 30) ] [ text err ]

                Nothing ->
                    none
            ]
        , column
            [ width fill
            , height fill
            , minHeightZero
            , scrollbarY
            , htmlAttribute
                (Html.Events.on "scroll"
                    (D.map3 Scroll
                        (D.at [ "target", "scrollTop" ] D.float)
                        (D.at [ "target", "scrollHeight" ] D.float)
                        (D.at [ "target", "clientHeight" ] D.float)
                        |> D.map ListScrolled
                    )
                )
            ]
            (List.map (listRow ws p) model.list.rows
                ++ [ if model.list.loading then
                        el [ padding 12, Font.color grey ] (text "Loading…")

                     else
                        none
                   ]
            )
        ]


crumbs : Model -> Element Msg
crumbs model =
    if List.isEmpty model.trail then
        none

    else
        wrappedRow [ spacing 6, Font.size 12 ]
            (List.indexedMap
                (\i c -> el [ pointer, Font.color orange, Events.onClick (GoCrumb i) ] (text (c.label ++ " ›")))
                model.trail
            )


badge : String -> Element msg
badge kind =
    el
        [ Font.size 10
        , paddingXY 5 2
        , Border.rounded 3
        , Font.color (rgb 1 1 1)
        , Background.color (kindColor kind)
        ]
        (text (kindLabel kind))


listRow : Workspace -> Params -> T.ListRow -> Element Msg
listRow ws p r =
    let
        selected =
            p.selected == Just r.name

        problems =
            Dict.get r.name ws.problems |> Maybe.withDefault []

        hard =
            List.any (\x -> x.severity == "hard") problems
    in
    row
        [ width fill
        , paddingXY 12 6
        , spacing 8
        , pointer
        , Events.onClick (Select r.name)
        , Background.color
            (if selected then
                rgb255 253 236 220

             else
                rgb255 255 255 255
            )
        , mouseOver [ Background.color (rgb255 248 248 248) ]
        ]
        [ badge r.kind
        , el [ width fill, clip ] (text r.name)
        , if hard then
            el [ Font.color (rgb255 200 30 30), Font.bold ] (text "!")

          else
            none
        ]



-- Right panel


rightPanel : Model -> Workspace -> Params -> Element Msg
rightPanel model ws p =
    column [ width fill, height fill, minHeightZero, scrollbarY, padding 24, spacing 18 ]
        (case ( p.selected, model.detail.header ) of
            ( Nothing, _ ) ->
                [ el [ Font.size 22, Font.bold ] (text ws.title)
                , overview ws
                , paragraph [ Font.color grey ] [ text "Choose a schema from the list." ]
                ]

            ( Just name, Nothing ) ->
                [ el [ Font.color grey ]
                    (text
                        (if model.detail.missing then
                            "There is no schema named " ++ name ++ "."

                         else
                            "Loading " ++ name ++ "…"
                        )
                    )
                ]

            ( Just _, Just header ) ->
                [ headerView ws header
                , tabBar p.tab
                , case p.tab of
                    Details ->
                        details model header

                    UsedBy ->
                        usedByView model header.name

                    Example ->
                        exampleView model header.name p.seed
                ]
        )


overview : Workspace -> Element Msg
overview ws =
    let
        all =
            Dict.values ws.problems |> List.concat

        count severity =
            List.length (List.filter (\x -> x.severity == severity) all)
    in
    paragraph []
        [ text
            (String.fromInt (count "hard")
                ++ " problems and "
                ++ String.fromInt (count "soft")
                ++ " warnings. Search for "
            )
        , el [ Font.family [ Font.monospace ] ] (text "problems")
        , text " to list the schemas that have them."
        ]


headerView : Workspace -> T.Header -> Element Msg
headerView ws header =
    column [ width fill, spacing 10 ]
        [ row [ spacing 10 ] [ el [ Font.size 24, Font.bold ] (text header.name), badge header.kind ]
        , if header.description == "" then
            el [ Font.color grey, Font.italic ] (text "No description.")

          else
            paragraph [] [ text header.description ]
        , if header.usageTips == "" then
            none

          else
            paragraph [ Font.color grey ] [ el [ Font.bold ] (text "Usage tips: "), text header.usageTips ]
        , column [ spacing 4 ]
            (Dict.get header.name ws.problems
                |> Maybe.withDefault []
                |> List.map
                    (\x ->
                        paragraph
                            [ Font.size 12
                            , Font.color
                                (if x.severity == "hard" then
                                    rgb255 180 30 30

                                 else
                                    rgb255 150 110 20
                                )
                            ]
                            [ text
                                ((if x.severity == "hard" then
                                    "Problem: "

                                  else
                                    "Warning: "
                                 )
                                    ++ x.detail
                                )
                            ]
                    )
            )
        ]


tabBar : Tab -> Element Msg
tabBar current =
    row [ spacing 4, width fill, Border.widthEach { bottom = 1, top = 0, left = 0, right = 0 }, Border.color line ]
        (List.map
            (\( tab, label ) ->
                el
                    [ paddingXY 12 8
                    , pointer
                    , Events.onClick (SetTab tab)
                    , Border.widthEach
                        { bottom =
                            if tab == current then
                                2

                            else
                                0
                        , top = 0
                        , left = 0
                        , right = 0
                        }
                    , Border.color orange
                    , Font.bold |> (\b -> if tab == current then b else Font.regular)
                    ]
                    (text label)
            )
            [ ( Details, "Details" ), ( UsedBy, "Used by" ), ( Example, "Example" ) ]
        )


section : String -> List (Element Msg) -> Element Msg
section title body =
    column [ width fill, spacing 8 ] (el [ Font.bold, Font.size 15 ] (text title) :: body)


schemaLink : String -> String -> Element Msg
schemaLink q name =
    el [ pointer, Font.color (rgb255 21 101 192), mouseOver [ Font.color orange ], Events.onClick (Drill q name) ] (text name)


firstLine : String -> String
firstLine s =
    let
        l =
            String.lines s |> List.head |> Maybe.withDefault ""
    in
    if String.length l > 140 then
        String.left 140 l ++ "…"

    else
        l


details : Model -> T.Header -> Element Msg
details model header =
    let
        refs =
            model.detail.references

        own relation =
            List.filter (\r -> r.relation == relation && r.via == header.name) refs

        inherited relation =
            List.filter (\r -> r.relation == relation && r.via /= header.name) refs

        drillQ =
            "in:" ++ header.name

        refList rs =
            column [ spacing 6 ]
                (List.map
                    (\r ->
                        row [ spacing 8 ]
                            [ badge r.kind
                            , schemaLink drillQ r.name
                            , if r.via /= header.name then
                                el [ Font.color grey, Font.size 12 ] (text ("through " ++ r.via))

                              else
                                none
                            ]
                    )
                    rs
                )
    in
    column [ width fill, spacing 22 ]
        (case header.kind of
            "element" ->
                [ valueCard model header.name
                , section "Item types" [ refList (own "allOf" ++ inherited "allOf") ]
                ]

            "item_type" ->
                [ valueCard model header.name
                , if List.isEmpty (refs |> List.filter (\r -> r.relation == "allOf")) then
                    none

                  else
                    section "Composes" [ refList (own "allOf" ++ inherited "allOf") ]
                ]

            "object" ->
                [ if List.isEmpty (own "allOf" ++ inherited "allOf") then
                    none

                  else
                    section "All of" [ refList (own "allOf" ++ inherited "allOf") ]
                , section ("Members (" ++ String.fromInt (List.length (own "properties" ++ inherited "properties")) ++ ")")
                    [ membersTable header.name (List.sortBy .name (own "properties" ++ inherited "properties")) ]
                ]

            _ ->
                [ column [ spacing 16 ]
                    (List.map
                        (\relation ->
                            if List.isEmpty (own relation) then
                                none

                            else
                                section
                                    (if relation == "items" then
                                        "Array of"

                                     else
                                        "Array of " ++ relationLabel relation
                                    )
                                    [ refList (own relation) ]
                        )
                        [ "items", "allOf", "oneOf", "anyOf" ]
                    )
                ]
        )


membersTable : String -> List T.Reference -> Element Msg
membersTable name members =
    table [ width fill, spacingXY 16 8 ]
        { data = members
        , columns =
            [ { header = el [ Font.color grey ] (text "Name")
              , width = shrink
              , view = \r -> schemaLink ("in:" ++ name) r.name
              }
            , { header = el [ Font.color grey ] (text "Kind")
              , width = shrink
              , view = \r -> badge r.kind
              }
            , { header = el [ Font.color grey ] (text "Value")
              , width = shrink
              , view = \r -> el [ Font.size 12 ] (text r.itemTypes)
              }
            , { header = el [ Font.color grey ] (text "Description")
              , width = fill
              , view =
                    \r ->
                        paragraph [ Font.size 12 ]
                            [ text (firstLine r.description)
                            , if r.via /= name then
                                el [ Font.color grey ] (text (" (from " ++ r.via ++ ")"))

                              else
                                none
                            ]
              }
            ]
        }


{-| An element's or item type's value at a glance: its primitives merged over the lineage,
and the options in effect -}
valueCard : Model -> String -> Element Msg
valueCard model name =
    let
        prims =
            T.primitives model.detail.primitives

        options =
            T.effectiveOptions model.detail.options

        drillQ =
            "in:" ++ name

        constraint p =
            case ( p.format, p.pattern ) of
                ( Just f, _ ) ->
                    "format " ++ f

                ( _, Just pat ) ->
                    "matches " ++ pat

                _ ->
                    ""
    in
    column [ width fill, spacing 16, padding 14, Border.width 1, Border.color line, Border.rounded 6 ]
        [ el [ Font.bold, Font.size 15 ] (text "Value")
        , table [ width fill, spacingXY 16 6 ]
            { data = prims
            , columns =
                [ { header = el [ Font.color grey ] (text "Primitive"), width = shrink, view = \( p, _ ) -> el [ Font.family [ Font.monospace ] ] (text p.prop) }
                , { header = el [ Font.color grey ] (text "Type")
                  , width = shrink
                  , view =
                        \( p, _ ) ->
                            text
                                ((if p.isArray then
                                    "array of " ++ p.jsonType

                                  else
                                    p.jsonType
                                 )
                                    ++ (if p.uniqueItems then
                                            ", unique"

                                        else
                                            ""
                                       )
                                )
                  }
                , { header = el [ Font.color grey ] (text "Constraint"), width = fill, view = \( p, _ ) -> paragraph [ Font.family [ Font.monospace ], Font.size 12 ] [ text (constraint p) ] }
                , { header = el [ Font.color grey ] (text "Required")
                  , width = shrink
                  , view =
                        \( p, _ ) ->
                            text
                                (if p.required then
                                    "yes"

                                 else
                                    ""
                                )
                  }
                , { header = el [ Font.color grey ] (text "Declared by")
                  , width = shrink
                  , view = \( _, sources ) -> wrappedRow [ spacing 6 ] (List.map (schemaLink drillQ) sources)
                  }
                ]
            }
        , column [ width fill, spacing 14 ]
            (List.map
                (\( field, opts ) ->
                    let
                        source =
                            List.head opts |> Maybe.map .source |> Maybe.withDefault ""
                    in
                    column [ width fill, spacing 6 ]
                        [ row [ spacing 6 ]
                            [ el [ Font.bold ] (text (field ++ " options (" ++ String.fromInt (List.length opts) ++ ")"))
                            , if source /= name then
                                row [ Font.color grey, Font.size 12, spacing 4 ] [ text "from", schemaLink drillQ source ]

                              else
                                none
                            ]
                        , table [ width fill, spacingXY 16 4 ]
                            { data = opts
                            , columns =
                                [ { header = none, width = shrink, view = \o -> el [ Font.family [ Font.monospace ] ] (text (T.showConst o.const)) }
                                , { header = none, width = shrink, view = \o -> text o.title }
                                , { header = none
                                  , width = fill
                                  , view =
                                        \o ->
                                            paragraph [ Font.size 12, Font.color grey ]
                                                [ text
                                                    (String.join " · "
                                                        (List.filter ((/=) "") [ firstLine o.description, o.constraints ])
                                                    )
                                                ]
                                  }
                                ]
                            }
                        ]
                )
                options
            )
        ]


usedByView : Model -> String -> Element Msg
usedByView model name =
    column [ width fill, spacing 12 ]
        [ row [ spacing 6, Font.size 12 ]
            [ el [ pointer, Font.color orange, Events.onClick (Drill ("contains*:" ++ name) name) ]
                (text ("List every schema that contains " ++ name ++ ", at any depth"))
            ]
        , case Dict.get name model.usedBy.users of
            Just [] ->
                el [ Font.color grey ] (text "No schema uses this one.")

            _ ->
                usersTree model name
        ]


usersTree : Model -> String -> Element Msg
usersTree model name =
    case Dict.get name model.usedBy.users of
        Nothing ->
            el [ Font.color grey ] (text "Loading…")

        Just users ->
            column [ spacing 6 ]
                (List.map
                    (\u ->
                        let
                            open =
                                Set.member u.name model.usedBy.open
                        in
                        column [ spacing 6 ]
                            [ row [ spacing 8 ]
                                [ el [ pointer, width (px 14), Font.color grey, Events.onClick (ToggleUsers u.name) ]
                                    (text
                                        (if open then
                                            "▾"

                                         else
                                            "▸"
                                        )
                                    )
                                , badge u.kind
                                , schemaLink ("contains:" ++ name) u.name
                                , el [ Font.color grey, Font.size 12 ] (text (relationLabel u.relation))
                                ]
                            , if open then
                                case Dict.get u.name model.usedBy.users of
                                    Just [] ->
                                        el [ paddingEach { left = 22, top = 0, right = 0, bottom = 0 }, Font.color grey, Font.size 12 ] (text "used by no other schema")

                                    _ ->
                                        el [ paddingEach { left = 22, top = 0, right = 0, bottom = 0 } ] (usersTree model u.name)

                              else
                                none
                            ]
                    )
                    users
                )



-- Example


exampleView : Model -> String -> Int -> Element Msg
exampleView model name seed =
    let
        example =
            model.example
    in
    column [ width fill, spacing 12 ]
        [ wrappedRow [ spacing 10 ]
            [ el [ Font.color grey ] (text ("Seed " ++ String.fromInt seed))
            , button [] Shuffle "Shuffle"
            , if Dict.isEmpty example.collapsed then
                none

              else
                button [] OpenLevel ("Open level " ++ String.fromInt (example.depth + 1))
            , button [] (Deliver "copy") "Copy"
            , button [] (Deliver "download") "Download"
            ]
        , case ( example.error, example.value ) of
            ( Just err, _ ) ->
                paragraph [ Font.color (rgb255 180 30 30) ] [ text err ]

            ( Nothing, Just value ) ->
                column [ Font.family [ Font.monospace ], Font.size 13, spacing 2, width fill ]
                    (jsonLines example.collapsed 0 [] Nothing ( name, False ) value True)

            ( Nothing, Nothing ) ->
                el [ Font.color grey ] (text "Generating…")
        ]


primitiveNames : List String
primitiveNames =
    [ "Value", "Unit", "Decimals", "Precision", "StartTime", "EndTime" ]


{-| The lines of an example. Keys are schema names, so each one drills into its schema; the
context is the schema the key belongs to, and whether it is inside an array, whose items'
members are found a level further down. A closed node offers to open the next level.
-}
jsonLines : Dict (List String) String -> Int -> List String -> Maybe String -> ( String, Bool ) -> T.Json -> Bool -> List (Element Msg)
jsonLines collapsed indent path key ( context, inArray ) value isLast =
    let
        lineOf parts =
            row [ paddingEach { left = indent * 18, top = 0, right = 0, bottom = 0 } ] parts

        comma =
            if isLast then
                ""

            else
                ","

        keyPart =
            case key of
                Nothing ->
                    []

                Just k ->
                    [ if List.member k primitiveNames then
                        el [ Font.color (rgb255 120 60 0) ] (text ("\"" ++ k ++ "\""))

                      else
                        el
                            [ pointer
                            , Font.color (rgb255 21 101 192)
                            , mouseOver [ Font.color orange ]
                            , Events.onClick
                                (Drill
                                    ((if inArray then
                                        "in*:"

                                      else
                                        "in:"
                                     )
                                        ++ context
                                    )
                                    k
                                )
                            ]
                            (text ("\"" ++ k ++ "\""))
                    , text ": "
                    ]

        childContext =
            case key of
                Just k ->
                    k

                Nothing ->
                    context

        children open close items childInArray toPath =
            let
                n =
                    List.length items
            in
            lineOf (keyPart ++ [ text open ])
                :: List.concat
                    (List.indexedMap
                        (\i ( k, v ) -> jsonLines collapsed (indent + 1) (path ++ [ toPath i k ]) k ( childContext, childInArray ) v (i == n - 1))
                        items
                    )
                ++ [ lineOf [ text (close ++ comma) ] ]
    in
    case value of
        T.JObject [] ->
            [ lineOf (keyPart ++ [ text ("{}" ++ comma) ]) ]

        T.JObject kvs ->
            children "{" "}" (List.map (\( k, v ) -> ( Just k, v )) kvs) False (\_ k -> Maybe.withDefault "" k)

        T.JArray [] ->
            [ lineOf (keyPart ++ [ text ("[]" ++ comma) ]) ]

        T.JArray items ->
            children "[" "]" (List.map (\v -> ( Nothing, v )) items) True (\i _ -> String.fromInt i)

        T.JNull ->
            case Dict.get path collapsed of
                Just schema ->
                    [ lineOf
                        (keyPart
                            ++ [ el [ pointer, Font.color orange, Events.onClick OpenLevel ] (text ("{ … " ++ schema ++ " }"))
                               , text comma
                               ]
                        )
                    ]

                Nothing ->
                    [ lineOf (keyPart ++ [ text ("null" ++ comma) ]) ]

        T.JString s ->
            [ lineOf (keyPart ++ [ el [ Font.color (rgb255 46 125 50) ] (text (E.encode 0 (E.string s) ++ comma)) ]) ]

        T.JNumber f ->
            [ lineOf (keyPart ++ [ el [ Font.color (rgb255 123 31 162) ] (text (String.fromFloat f ++ comma)) ]) ]

        T.JBool b ->
            [ lineOf
                (keyPart
                    ++ [ text
                            ((if b then
                                "true"

                              else
                                "false"
                             )
                                ++ comma
                            )
                       ]
                )
            ]
