module Requests exposing
    ( andThen
    , applyEdit
    , ask
    , closeWorkspace
    , compareWith
    , forEdit
    , forget
    , isPending
    , isSave
    , isSaving
    , isSearchSuggest
    , load
    , loadExample
    , loadForks
    , loadMore
    , loadPulls
    , loadRefs
    , moveWorkspace
    , openTab
    , query
    , refresh
    , refreshList
    , refreshPull
    , requestChanges
    , requestCompare
    , savingNow
    , send
    , setParams
    , setParamsOf
    , settle
    , show
    , stamp
    )

{-| Asking the bridge for what a page shows, and opening, moving and closing tabs.
-}

import Browser.Navigation as Nav
import Dialogs exposing (moveDialog)
import Dict
import Edit exposing (Edit)
import GitHub exposing (sourceTitle)
import Model exposing (..)
import Ports
import Query exposing (Query)
import Request exposing (Request)
import Route exposing (Params, Route(..), SchemaTab(..), Source(..))
import Search
import Set
import Taxonomy as T
import Time


send : Purpose -> Request -> Model -> ( Model, Cmd Msg )
send purpose request model =
    ( { model | nextId = model.nextId + 1, pending = Dict.insert model.nextId purpose model.pending }
    , Ports.toBridge (Request.encode model.nextId request)
    )


{-| A request about a tab, whose answer goes to it -}
ask : String -> TabPurpose -> Request.TabRequest -> Model -> ( Model, Cmd Msg )
ask db purpose request =
    send (InTab db purpose) (Request.About db request)


query : TabPurpose -> String -> Query -> Model -> ( Model, Cmd Msg )
query purpose db q =
    ask db purpose (Request.Query q)


{-| Forgets a tab's requests for some purposes: their answers are no use any more -}
forget : String -> (TabPurpose -> Bool) -> Model -> Model
forget db drop model =
    { model
        | pending =
            Dict.filter
                (\_ purpose ->
                    case purpose of
                        InTab d p ->
                            not (d == db && drop p)

                        _ ->
                            True
                )
                model.pending
    }


isPending : String -> (TabPurpose -> Bool) -> Model -> Bool
isPending db p model =
    Dict.values model.pending
        |> List.any
            (\purpose ->
                case purpose of
                    InTab d x ->
                        d == db && p x

                    _ ->
                        False
            )


{-| The four queries of the schema shown -}
isSave : TabPurpose -> Bool
isSave p =
    case p of
        PSave _ ->
            True

        _ ->
            False


{-| Whether the tab's file is being saved, while which it can be read and not edited: the bridge
refuses an edit then, and the page offers none -}
isSaving : String -> Model -> Bool
isSaving db =
    isPending db isSave


{-| Whether the file on screen is being saved -}
savingNow : Model -> Bool
savingNow model =
    currentTab model |> Maybe.map (\( db, _ ) -> isSaving db model) |> Maybe.withDefault False


isDetail : TabPurpose -> Bool
isDetail p =
    List.member p [ PHeader, PReferences, PPrimitives, PEnumConsts ]


{-| Everything asked for the schema shown, which another schema has no use for -}
isSchema : TabPurpose -> Bool
isSchema p =
    case p of
        PUsers _ ->
            True

        PSuggest ForPicker ->
            True

        PSuggestMore ForPicker ->
            True

        _ ->
            isDetail p || List.member p [ PExample, PDefinition ]


isSearchSuggest : TabPurpose -> Bool
isSearchSuggest p =
    case p of
        PSuggest (ForSearch _) ->
            True

        _ ->
            False


isCompare : TabPurpose -> Bool
isCompare p =
    case p of
        PCompare _ ->
            True

        _ ->
            False


{-| Settling drafts go once the schema has reloaded: unless typed over since -}
settle : String -> Model -> Model
settle db model =
    if isPending db isDetail model then
        model

    else
        setSchema db
            (\page ->
                { page
                    | drafts =
                        List.foldl
                            (\( key, typed ) ->
                                Dict.update key
                                    (\d ->
                                        if Maybe.map .text d == Just typed && Maybe.andThen .error d == Nothing then
                                            Nothing

                                        else
                                            d
                                    )
                            )
                            page.drafts
                            page.settling
                    , settling = []
                }
            )
            model


andThen : (Model -> ( Model, Cmd Msg )) -> ( Model, Cmd Msg ) -> ( Model, Cmd Msg )
andThen f ( model, cmd ) =
    let
        ( next, cmd2 ) =
            f model
    in
    ( next, Cmd.batch [ cmd, cmd2 ] )


{-| The taxonomy repository's forks, asked for once, when an owner or repository field is
first entered -}
loadForks : Model -> ( Model, Cmd Msg )
loadForks model =
    if model.gitHub.forks /= Nothing || List.member PForks (Dict.values model.pending) then
        ( model, Cmd.none )

    else
        send PForks Request.Forks model


{-| A repository's branches and tags, asked for once each -}
loadRefs : String -> String -> Model -> ( Model, Cmd Msg )
loadRefs owner repo model =
    let
        key =
            String.trim owner ++ "/" ++ String.trim repo
    in
    if String.trim owner == "" || String.trim repo == "" || Dict.member key model.gitHub.refs || List.member (PRefs key) (Dict.values model.pending) then
        ( model, Cmd.none )

    else
        send (PRefs key) (Request.Refs { owner = String.trim owner, repo = String.trim repo }) model


{-| A moment as yyyymmdd-hhmm in UTC, which makes a branch name unlikely to be taken -}
stamp : Time.Posix -> String
stamp t =
    let
        two n =
            String.padLeft 2 '0' (String.fromInt n)

        month =
            case Time.toMonth Time.utc t of
                Time.Jan -> 1
                Time.Feb -> 2
                Time.Mar -> 3
                Time.Apr -> 4
                Time.May -> 5
                Time.Jun -> 6
                Time.Jul -> 7
                Time.Aug -> 8
                Time.Sep -> 9
                Time.Oct -> 10
                Time.Nov -> 11
                Time.Dec -> 12
    in
    String.fromInt (Time.toYear Time.utc t)
        ++ two month
        ++ two (Time.toDay Time.utc t)
        ++ "-"
        ++ two (Time.toHour Time.utc t)
        ++ two (Time.toMinute Time.utc t)


{-| Drops a tab, here and in the bridge, which discards its file even when still loading. What
was asked for it is forgotten. -}
dropTab : String -> Model -> ( Model, Cmd Msg )
dropTab db model =
    send PClose
        (Request.About db Request.Close)
        (forget db (\_ -> True) { model | tabs = Dict.remove db model.tabs })


{-| Closes a tab. Closing the one on screen goes to the tab after it,
or the one before when it was last, or home when it was the only one. -}
closeWorkspace : String -> Model -> ( Model, Cmd Msg )
closeWorkspace db model =
    let
        dbs =
            Dict.keys model.tabs

        next =
            case List.drop 1 (dropWhileNot db dbs) of
                after :: _ ->
                    Just after

                [] ->
                    List.filter ((/=) db) dbs |> List.reverse |> List.head

        ( closed, cmd ) =
            dropTab db model
    in
    if model.page == OnTab db then
        ( closed
        , Cmd.batch
            [ cmd
            , Nav.pushUrl model.key
                (next
                    |> Maybe.andThen (\d -> Dict.get d model.tabs)
                    |> Maybe.map (.source >> tabUrl model)
                    |> Maybe.withDefault "/"
                )
            ]
        )

    else
        ( closed, cmd )


dropWhileNot : a -> List a -> List a
dropWhileNot x xs =
    case xs of
        [] ->
            []

        y :: rest ->
            if y == x then
                xs

            else
                dropWhileNot x rest


{-| Adds a tab for the source, or starts a failed one again, and loads its file into it. What
is on screen stays: showing the tab is the URL's part. -}
openTab : Source -> String -> Params -> Request.File -> Model -> ( Model, Cmd Msg )
openTab source title params file model =
    let
        db =
            Route.dbName source
    in
    ask db
        POpen
        (Request.Open file)
        { model
            | tabs = Dict.insert db { source = source, title = title, params = params, file = Loading } model.tabs
            , error = Nothing
        }


{-| Shows what a URL names. A tab already open takes the URL's params; a source without a tab
gets one, and its file starts loading. -}
show : Route -> Model -> ( Model, Cmd Msg )
show route model =
    case route of
        InWorkspace source p ->
            let
                db =
                    Route.dbName source

                shown =
                    { model | page = OnTab db }
            in
            if Dict.member db model.tabs then
                goTo db p shown
                    |> andThen
                        (if model.page == OnTab db then
                            \m -> ( m, Cmd.none )

                         else
                            -- what it is compared with may have changed in its own tab since
                            requestCompare db
                        )

            else
                case source of
                    Local _ ->
                        ( { model
                            | page = Start
                            , error = Just "That file was opened before the page reloaded, or in another browser tab. Open it again."
                          }
                        , Nav.replaceUrl model.key "/"
                        )

                    _ ->
                        openTab source (sourceTitle model.gitHub source) p (Request.From source) shown

        _ ->
            loadPulls { model | page = Start }


{-| Gives a tab new params and loads what they change -}
goTo : String -> Params -> Model -> ( Model, Cmd Msg )
goTo db p model =
    case Dict.get db model.tabs of
        Just tab ->
            load db (Just tab.params) (setTab db (\t -> { t | params = p }) model)

        Nothing ->
            ( model, Cmd.none )


{-| Changes a tab's params: through the URL when it is on screen, which then loads what is
needed, and at once when it is not -}
setParamsOf : String -> Bool -> (Params -> Params) -> Model -> ( Model, Cmd Msg )
setParamsOf db push f model =
    case Dict.get db model.tabs of
        Just tab ->
            if model.page == OnTab db then
                ( model
                , (if push then
                    Nav.pushUrl

                   else
                    Nav.replaceUrl
                  )
                    model.key
                    (Route.toString (InWorkspace tab.source (f tab.params)))
                )

            else
                goTo db (f tab.params) model

        Nothing ->
            ( model, Cmd.none )


{-| The same for the tab on screen -}
setParams : Bool -> (Params -> Params) -> Model -> ( Model, Cmd Msg )
setParams push f =
    onCurrent (\db _ _ -> setParamsOf db push f)


{-| Loads what a tab's params show, in its open file: all of it when old is Nothing, else what
differs from the params it had. A tab whose file is not open loads it all when it is. -}
load : String -> Maybe Params -> Model -> ( Model, Cmd Msg )
load db old model =
    case ( Dict.get db model.tabs |> Maybe.map .params, workspaceIn db model ) of
        ( Just p, Just _ ) ->
            let
                differs part =
                    Maybe.map part old /= Just (part p)

                when condition step m =
                    if condition then
                        step m

                    else
                        ( m, Cmd.none )
            in
            -- back to a step of the trail (the back button): the trail ends before it
            ( setList db (\l -> { l | trail = takeWhile (\c -> c.q /= p.q || c.selected /= p.selected) l.trail }) model, Cmd.none )
                |> andThen
                    (when (Maybe.map .q old /= Just p.q)
                        (\m ->
                            loadList db
                                p.q
                                (setList db
                                    (\l ->
                                        -- the box's own edits are already in the URL; others (drilling, back) refill it
                                        if Search.toQuery l.searchBox == p.q then
                                            l

                                        else
                                            { l | searchBox = Search.fromQuery p.q, completions = [] }
                                    )
                                    m
                                )
                        )
                    )
                |> andThen (when (Maybe.map .selected old /= Just p.selected) (loadDetail db p.selected))
                |> andThen (loadTab db p)
                |> andThen
                    (when (p.changes && Maybe.map .changes old /= Just True)
                        (setChanges db (\c -> { c | confirmRevert = Nothing }) >> requestChanges db)
                    )
                |> andThen
                    (when (p.changes && p.compare /= Nothing && (Maybe.map .compare old /= Just p.compare || Maybe.map .changes old /= Just True))
                        (\m ->
                            let
                                shows c =
                                    Maybe.map .with c.compared == p.compare
                            in
                            requestCompare db
                                (setChanges db
                                    (\c ->
                                        if shows c then
                                            c

                                        else
                                            { c | unticked = [], compareError = Nothing }
                                    )
                                    m
                                )
                        )
                    )

        _ ->
            ( model, Cmd.none )


loadList : String -> String -> Model -> ( Model, Cmd Msg )
loadList db q model =
    let
        search =
            searchIn db q model
    in
    -- the rows and count on screen stay until the new ones arrive, so typing does not flash
    ( model
        |> forget db (\p -> List.member p [ PListPage, PListCount, PListRefresh ])
        |> setList db (\l -> { l | search = search, state = Replacing })
    , Cmd.none
    )
        |> andThen (query PListCount db (Query.ListCount search))
        |> andThen (query PListPage db (Query.ListPage { search = search, after = "", limit = T.pageSize }))


loadMore : Model -> ( Model, Cmd Msg )
loadMore =
    onCurrent
        (\db _ ws model ->
            let
                l =
                    ws.list

                waiting =
                    List.member l.state [ Replacing, Extending, Refreshing ]
            in
            case List.reverse l.rows of
                last :: _ ->
                    if waiting || Just (List.length l.rows) == l.count then
                        ( model, Cmd.none )

                    else
                        setList db (\x -> { x | state = Extending }) model
                            |> query PListPage db (Query.ListPage { search = l.search, after = last.name, limit = T.pageSize })

                [] ->
                    ( model, Cmd.none )
        )


{-| Shows another schema, or none, on a page of its own -}
loadDetail : String -> Maybe String -> Model -> ( Model, Cmd Msg )
loadDetail db selected model =
    model
        |> forget db isSchema
        |> setWorkspace db (\ws -> { ws | schema = Maybe.map schemaPage selected })
        |> queryDetail db selected


{-| The queries of the schema shown, or of the overview when there is none -}
queryDetail : String -> Maybe String -> Model -> ( Model, Cmd Msg )
queryDetail db selected model =
    case selected of
        Nothing ->
            query POverview db Query.Overview model

        Just name ->
            query PHeader db (Query.Header name) model
                |> andThen (query PReferences db (Query.References name))
                |> andThen (query PPrimitives db (Query.Primitives name))
                |> andThen (query PEnumConsts db (Query.EnumConsts name))


{-| What the schema's tab shows, unless it is there -}
loadTab : String -> Params -> Model -> ( Model, Cmd Msg )
loadTab db p model =
    case ( p.tab, workspaceIn db model |> Maybe.andThen .schema ) of
        ( Example, Just page ) ->
            if page.example.for == Just ( page.name, p.seed, page.example.depth ) then
                ( model, Cmd.none )

            else
                loadExample db p.seed page.example model

        ( OpenApi, Just page ) ->
            if page.definition.for == Just page.name then
                ( model, Cmd.none )

            else
                loadDefinition db page model

        ( UsedBy, Just page ) ->
            if page.usedBy.root == Just page.name then
                ( model, Cmd.none )

            else
                setSchema db (\s -> { s | usedBy = { emptyUsedBy | root = Just page.name } }) model
                    |> query (PUsers page.name) db (Query.Users page.name)

        _ ->
            ( model, Cmd.none )


{-| Asks for the example the state describes: how deep, and which nodes are opened -}
loadExample : String -> Int -> ExampleState -> Model -> ( Model, Cmd Msg )
loadExample db seed example model =
    case workspaceIn db model |> Maybe.andThen .schema of
        Just page ->
            model
                |> forget db ((==) PExample)
                |> setSchema db (\s -> { s | example = { example | for = Just ( page.name, seed, example.depth ), error = Nothing } })
                |> ask db
                    PExample
                    (Request.Example { schema = page.name, seed = seed, depth = example.depth, open = example.opened })

        Nothing ->
            ( model, Cmd.none )


loadDefinition : String -> SchemaPage -> Model -> ( Model, Cmd Msg )
loadDefinition db page model =
    let
        definition =
            page.definition
    in
    model
        |> forget db ((==) PDefinition)
        |> setSchema db (\s -> { s | definition = { definition | for = Just page.name, error = Nothing } })
        |> ask db PDefinition (Request.Definition page.name)


{-| After a change: everything the tab shows again, in place. The list reloads as many rows as
it showed and the panels keep their content until the new rows arrive, so nothing jumps and
focus stays where it was. -}
refresh : String -> Model -> ( Model, Cmd Msg )
refresh db model =
    case Dict.get db model.tabs |> Maybe.map .params of
        Just p ->
            model
                |> forget db (\x -> isDetail x || List.member x [ PExample, PDefinition ])
                |> setSchema db
                    (\s ->
                        let
                            example =
                                s.example

                            definition =
                                s.definition
                        in
                        { s
                            | example = { example | for = Nothing }
                            , definition = { definition | for = Nothing }
                            , usedBy = emptyUsedBy
                        }
                    )
                |> setList db (\l -> { l | search = searchIn db p.q model })
                |> refreshList db
                |> andThen (queryDetail db p.selected)
                |> andThen (loadTab db p)

        Nothing ->
            ( model, Cmd.none )


{-| The list again after a change, as many rows as it had, and the members open in it -}
refreshList : String -> Model -> ( Model, Cmd Msg )
refreshList db model =
    case workspaceIn db model of
        Just { list } ->
            model
                |> forget db (\x -> List.member x [ PListPage, PListCount, PListRefresh ])
                |> setList db (\l -> { l | state = Refreshing })
                |> query PListCount db (Query.ListCount list.search)
                |> andThen
                    (query PListRefresh
                        db
                        (Query.ListPage { search = list.search, after = "", limit = max T.pageSize (List.length list.rows) })
                    )
                |> andThen (reloadListMembers db)

        Nothing ->
            ( model, Cmd.none )


{-| After an edit, the members of the list's open objects and arrays load again; the old
ones stay on screen until they arrive -}
reloadListMembers : String -> Model -> ( Model, Cmd Msg )
reloadListMembers db model =
    workspaceIn db model
        |> Maybe.map (.list >> .open >> Set.toList)
        |> Maybe.withDefault []
        |> List.filterMap (List.reverse >> List.head)
        |> Set.fromList
        |> Set.foldl
            (\name -> andThen (query (PListMembers name) db (Query.Members name)))
            ( forget db
                (\x ->
                    case x of
                        PListMembers _ ->
                            True

                        _ ->
                            False
                )
                model
            , Cmd.none
            )


{-| A query of the search box, with what it needs to know of the tab -}
searchIn : String -> String -> Model -> Query.Search
searchIn db q model =
    let
        ws =
            workspaceIn db model
    in
    { filters = Search.parse q
    , problems = ws |> Maybe.map (.problems >> Dict.keys) |> Maybe.withDefault []
    , changed = ws |> Maybe.map (.changes >> .changed) |> Maybe.withDefault []
    }


requestChanges : String -> Model -> ( Model, Cmd Msg )
requestChanges db model =
    ask db PChanges Request.Changes (forget db ((==) PChanges) model)


{-| Asks for the edits that would make the workspace match what it is compared with, when
the Changes view compares it with something -}
requestCompare : String -> Model -> ( Model, Cmd Msg )
requestCompare db model =
    case ( Dict.get db model.tabs |> Maybe.map .params, workspaceIn db model ) of
        ( Just p, Just _ ) ->
            case ( p.changes, p.compare ) of
                ( True, Just other ) ->
                    ask db
                        (PCompare other)
                        (Request.Compare other)
                        (forget db isCompare model)

                _ ->
                    ( model, Cmd.none )

        _ ->
            ( model, Cmd.none )


applyEdit : String -> After -> Edit -> Model -> ( Model, Cmd Msg )
applyEdit db after edit =
    ask db (PApply after) (Request.Apply edit)


{-| What a list of edits holds for the one at i: the edits it needs, or is needed by -}
forEdit : Int -> List (List Int) -> List Int
forEdit i lists =
    List.drop i lists |> List.head |> Maybe.withDefault [ i ]


{-| The taxonomy repository's open pull requests, for the start screen: asked for once a
page load, and again after a failure -}
loadPulls : Model -> ( Model, Cmd Msg )
loadPulls model =
    let
        gitHub =
            model.gitHub

        listed =
            case gitHub.pulls of
                Just (Ok _) ->
                    True

                _ ->
                    False
    in
    if listed || List.member PPulls (Dict.values model.pending) then
        ( model, Cmd.none )

    else
        send PPulls Request.Pulls { model | gitHub = { gitHub | pulls = Nothing } }


{-| Gives a workspace a new source, which a save to a new branch or a new pull request does:
it is known by its source, here and in the bridge, and the URL follows when it is on screen.
What was asked for it and the dialog about it follow too. A tab that already has that source
is closed first. Its changes are counted again. -}
moveWorkspace : String -> Source -> Model -> ( Model, Cmd Msg )
moveWorkspace db source model =
    let
        to =
            Route.dbName source
    in
    if to == db then
        requestChanges db model

    else
        (if Dict.member to model.tabs then
            dropTab to model

         else
            ( model, Cmd.none )
        )
            |> andThen (\m -> ( renameTab db to source m, Cmd.none ))
            |> andThen
                (send (InTab to PRename) (Request.About db (Request.Rename to)))
            |> andThen
                (\m ->
                    ( m
                    , if m.page == OnTab to then
                        -- the page is the new name already, so this loads nothing
                        Nav.replaceUrl m.key (tabUrl m source)

                      else
                        Cmd.none
                    )
                )


renameTab : String -> String -> Source -> Model -> Model
renameTab from to source model =
    case Dict.get from model.tabs of
        Just tab ->
            { model
                | tabs = model.tabs |> Dict.remove from |> Dict.insert to { tab | source = source, title = sourceTitle model.gitHub source }
                , pending =
                    Dict.map
                        (\_ purpose ->
                            case purpose of
                                InTab d p ->
                                    if d == from then
                                        InTab to p

                                    else
                                        purpose

                                _ ->
                                    purpose
                        )
                        model.pending
                , page =
                    if model.page == OnTab from then
                        OnTab to

                    else
                        model.page
                , dialog = Maybe.map (moveDialog from to) model.dialog
            }

        Nothing ->
            model


{-| The pull request bar's facts, asked for again: after signing in, which tells whether
one can merge, and on Refresh -}
refreshPull : String -> Model -> ( Model, Cmd Msg )
refreshPull db model =
    case workspaceIn db model |> Maybe.andThen (.saved >> .pull) of
        Just pr ->
            forget db ((==) PPull) model
                |> send (InTab db PPull) (Request.Pull { repo = pr.repo, number = pr.number })

        Nothing ->
            ( model, Cmd.none )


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


{-| Compares the tab on screen with another taxonomy, or with where it was opened -}
compareWith : Maybe Source -> Model -> ( Model, Cmd Msg )
compareWith other model =
    editChanges (\c -> { c | compareOther = False, compareError = Nothing }) model
        |> andThen (setParams True (\p -> { p | compare = other }))
