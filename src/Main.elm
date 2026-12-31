module Main exposing (main)

{-| The editor: workspaces, each with a list of schemas on the left and the selected
schema on the right (design doc, Workspace UI). What it knows is in Model, and what it shows in
View. Here is how it starts and what each message does, but for those of the dialogs, the
source forms and the editor, which have modules under Update. Answers has what each answer
from the bridge does.
-}

import Answer
import Answers exposing (changeLogMarkdown, respond, searchLabel, setUser, userChanged)
import Browser
import Browser.Dom as Dom
import Browser.Navigation as Nav
import Dialogs exposing (showDialog)
import Dict
import File
import File.Select
import Json.Decode as D
import Model exposing (..)
import Ports
import Query
import Random
import Request exposing (Request)
import Requests exposing (andThen, ask, closeWorkspace, compareWith, forEdit, forget, isSearchSuggest, loadExample, loadMore, openTab, query, refreshPull, send, setParams, show)
import Route exposing (Source(..))
import Search
import Set
import Suggest exposing (blankOffer, searchUpdated, visibleCompletions)
import Task
import Update.Dialog as Dialog
import Update.Editor as Editor
import Update.SourceForm as SourceForm
import Url exposing (Url)
import View exposing (view)


main : Program D.Value Model Msg
main =
    Browser.application
        { init = init
        , view = view
        , update = update
        , subscriptions = \_ -> Ports.fromBridge FromBridge
        , onUrlRequest = UrlRequested
        , onUrlChange = UrlChanged
        }


init : D.Value -> Url -> Nav.Key -> ( Model, Cmd Msg )
init flags url key =
    let
        taxonomyRepo =
            taxonomyRepoOf flags
    in
    show (Route.fromUrl url)
        { key = key
        , page = Start
        , tabs = Dict.empty
        , nextId = 1
        , pending = Dict.empty
        , nextLocal = 1
        , dialog = Nothing
        , gitHub =
            { taxonomyRepo = taxonomyRepo
            , signIn = D.decodeValue (D.field "gitHubSignIn" D.bool) flags |> Result.withDefault False

            -- kept by the bridge across a reload
            , user =
                D.decodeValue (D.field "gitHub" Answer.user) flags
                    |> Result.toMaybe
            , forks = Nothing
            , refs = Dict.empty
            , pulls = Nothing
            }
        , startForm = emptySourceForm taxonomyRepo "main"
        , editing = False
        , exportMenu = False
        , status = Nothing
        , error = Nothing
        }


update : Msg -> Model -> ( Model, Cmd Msg )
update msg model =
    case msg of
        UrlRequested (Browser.Internal url) ->
            ( model, Nav.pushUrl model.key (Url.toString url) )

        UrlRequested (Browser.External href) ->
            ( model, Nav.load href )

        UrlChanged url ->
            show (Route.fromUrl url) model

        FromBridge value ->
            case Answer.read (D.map2 Tuple.pair (D.field "id" D.int) (D.field "tag" D.string)) value of
                -- another tab signed in or out, or the sign-in ended
                Ok ( 0, _ ) ->
                    case Answer.read (D.field "user" (D.nullable Answer.user)) value of
                        Ok user ->
                            userChanged user model

                        Err why ->
                            ( { model | error = Just why }, Cmd.none )

                Ok ( id, tag ) ->
                    case Dict.get id model.pending of
                        Just purpose ->
                            respond purpose tag value { model | pending = Dict.remove id model.pending }

                        Nothing ->
                            ( model, Cmd.none )

                Err why ->
                    ( { model | error = Just why }, Cmd.none )

        SignOut ->
            send PSignOut Request.SignOut (setUser Nothing model)

        RefreshPull ->
            onCurrent (\db _ _ -> refreshPull db) model

        InDialog dialogMsg ->
            Dialog.update dialogMsg model

        InSourceForm place formMsg ->
            SourceForm.update place formMsg model

        InEditor editorMsg ->
            Editor.update editorMsg model

        CloseWorkspace db ->
            case ( Dict.get db model.tabs, workspaceIn db model ) of
                ( Just tab, Just ws ) ->
                    if ws.changes.unsaved > 0 then
                        ( showDialog (AboutTab db (CloseWorkspaceDialog { title = tab.title, changes = ws.changes.unsaved })) model, Cmd.none )

                    else
                        closeWorkspace db model

                _ ->
                    -- still loading, or failed to: nothing to lose
                    closeWorkspace db model

        OpenAgain db ->
            case Dict.get db model.tabs of
                Just tab ->
                    openTab tab.source tab.title tab.params (Request.From tab.source) model

                Nothing ->
                    ( model, Cmd.none )

        OpenBundled ->
            ( model, Nav.pushUrl model.key (tabUrl model Bundled) )

        PickFile ->
            ( model, File.Select.file [ ".yaml", ".yml", "application/yaml", "text/yaml" ] FilePicked )

        FilePicked file ->
            ( model, Task.perform (FileRead (File.name file)) (File.toString file) )

        FileRead name text ->
            let
                source =
                    Local model.nextLocal
            in
            openTab source
                (name ++ " (local)")
                defaultParams
                (Request.Text text)
                { model | nextLocal = model.nextLocal + 1 }
                |> andThen (\m -> ( m, Nav.pushUrl m.key (tabUrl m source) ))

        SearchChanged input ->
            searchUpdated (\box -> Search.typed box.pills input) model

        SearchKey key ->
            onCurrent
                (\_ _ ws m ->
                    let
                        shown =
                            visibleCompletions ws.list

                        move by =
                            editList (\l -> { l | completionIndex = modBy (max 1 (List.length shown)) (l.completionIndex + by) }) m
                    in
                    case key of
                        "ArrowDown" ->
                            move 1

                        "ArrowUp" ->
                            move -1

                        "Escape" ->
                            editList (\l -> { l | completions = [] }) m

                        "Backspace" ->
                            case Search.backspace ws.list.searchBox of
                                Just box ->
                                    searchUpdated (always box) m

                                Nothing ->
                                    ( m, Cmd.none )

                        _ ->
                            -- Enter and Tab take the highlighted completion
                            case List.drop ws.list.completionIndex shown |> List.head of
                                Just ( chosen, _ ) ->
                                    update (AcceptCompletion chosen) m

                                Nothing ->
                                    ( m, Cmd.none )
                )
                model

        AcceptCompletion chosen ->
            searchUpdated (\box -> Search.typed box.pills (Search.accept box.input chosen)) model

        RemovePill i ->
            searchUpdated (Search.remove i) model

        SearchFocused ->
            editList (\l -> { l | completions = blankOffer l.searchBox, completionIndex = 0 }) model

        CloseCompletions ->
            onCurrent (\db _ _ m -> ( m |> forget db isSearchSuggest |> setList db (\l -> { l | completions = [] }), Cmd.none )) model

        ListScrolled s ->
            if s.top + s.client >= s.height - 300 then
                loadMore model

            else
                ( model, Cmd.none )

        Select name ->
            -- picking a schema shows it, so the Changes view closes
            setParams True (\p -> { p | selected = Just name, changes = False, compare = Nothing }) model

        Drill q name ->
            onCurrent
                (\db p _ m ->
                    setList db (\l -> { l | trail = l.trail ++ [ { label = Maybe.withDefault (searchLabel p.q) p.selected, q = p.q, selected = p.selected } ] }) m
                        |> setParams True (\x -> { x | q = q, selected = Just name })
                )
                model

        SearchFor q ->
            setParams True (\p -> { p | q = q, selected = Nothing }) model

        GoCrumb i ->
            onCurrent
                (\db _ ws m ->
                    case List.drop i ws.list.trail of
                        crumb :: _ ->
                            setList db (\l -> { l | trail = List.take i l.trail }) m
                                |> setParams True (\p -> { p | q = crumb.q, selected = crumb.selected })

                        [] ->
                            ( m, Cmd.none )
                )
                model

        SetTab tab ->
            setParams False (\p -> { p | tab = tab }) model

        ToggleListMembers path ->
            onCurrent
                (\db _ ws m ->
                    let
                        name =
                            List.reverse path |> List.head |> Maybe.withDefault ""
                    in
                    if Set.member path ws.list.open then
                        ( setList db (\l -> { l | open = Set.remove path l.open }) m, Cmd.none )

                    else
                        setList db (\l -> { l | open = Set.insert path l.open }) m
                            |> (if Dict.member name ws.list.members then
                                    \opened -> ( opened, Cmd.none )

                                else
                                    query (PListMembers name) db (Query.Members name)
                               )
                )
                model

        ToggleUsers name ->
            onCurrent
                (\db _ ws m ->
                    let
                        usedBy =
                            Maybe.map .usedBy ws.schema |> Maybe.withDefault emptyUsedBy

                        open change =
                            setSchema db (\s -> { s | usedBy = { usedBy | open = change name usedBy.open } }) m
                    in
                    if Set.member name usedBy.open then
                        ( open Set.remove, Cmd.none )

                    else if Dict.member name usedBy.users then
                        ( open Set.insert, Cmd.none )

                    else
                        open Set.insert |> query (PUsers name) db (Query.Users name)
                )
                model

        FocusSearch ->
            ( model, Task.attempt (\_ -> Ignored) (Dom.focus "search") )

        Ignored ->
            ( model, Cmd.none )

        OpenLevel ->
            onExample (\e -> { e | depth = e.depth + 1 }) model

        OpenExampleAt path ->
            onExample (\e -> { e | opened = path :: e.opened }) model

        ToggleFold i ->
            editSchema
                (\s ->
                    let
                        definition =
                            s.definition

                        toggle =
                            if Set.member i definition.unfolded then
                                Set.remove

                            else
                                Set.insert
                    in
                    { s | definition = { definition | unfolded = toggle i definition.unfolded } }
                )
                model

        DeliverDefinition how ->
            onCurrent
                (\db p _ ->
                    send (PDeliver (delivered how ++ " the definition."))
                        (Request.About db (Request.DeliverDefinition how (Maybe.withDefault "" p.selected)))
                )
                model

        Shuffle ->
            ( model, Random.generate NewSeed (Random.int 2 999999) )

        NewSeed seed ->
            setParams False (\p -> { p | seed = seed }) model

        Deliver how ->
            onCurrent
                (\db p _ m ->
                    send (PDeliver (delivered how ++ " the whole example."))
                        (Request.About db (Request.DeliverExample how { schema = Maybe.withDefault "" p.selected, seed = p.seed }))
                        { m | status = Just "Generating the whole example…" }
                )
                model

        ExportYaml form ->
            onCurrent
                (\db _ _ m ->
                    send (PDeliver "Exported the taxonomy.")
                        (Request.About db (Request.Export form))
                        { m | exportMenu = False }
                )
                model

        ToggleExportMenu ->
            ( { model | exportMenu = not model.exportMenu }, Cmd.none )

        DismissError ->
            ( { model | error = Nothing }, Cmd.none )

        ShowChanges shown ->
            setParams True (\p -> { p | changes = shown, compare = Nothing }) model

        ShowEdits shown ->
            editChanges (\c -> { c | showEdits = shown }) model

        ChooseCompare choice ->
            case choice of
                CompareSource ->
                    compareWith Nothing model

                CompareWith other ->
                    compareWith (Just other) model

                CompareOther ->
                    -- the fields start on what it is compared with, when that is on GitHub
                    onCurrent
                        (\db p _ m ->
                            ( setChanges db
                                (\c ->
                                    let
                                        f =
                                            c.compareForm
                                    in
                                    { c
                                        | compareOther = True
                                        , compareError = Nothing
                                        , compareForm =
                                            case p.compare of
                                                Just (GitHub g) ->
                                                    { f | owner = g.owner, repo = g.repo, ref = g.ref }

                                                _ ->
                                                    f
                                    }
                                )
                                m
                            , Cmd.none
                            )
                        )
                        model

        ToggleCompared i ->
            editChanges
                (\c ->
                    case c.compared of
                        Just { changes } ->
                            { c
                                | unticked =
                                    if List.member i c.unticked then
                                        -- ticking an edit ticks the edits it needs
                                        List.filter (\j -> not (List.member j (forEdit i changes.needs))) c.unticked

                                    else
                                        -- unticking it unticks the edits that need it
                                        Set.toList (Set.fromList (c.unticked ++ forEdit i changes.neededBy))
                            }

                        Nothing ->
                            c
                )
                model

        BringIn ->
            onCurrent
                (\db _ ws m ->
                    case ws.changes.compared of
                        Just c ->
                            ask db
                                (PApply AfterBringIn)
                                (Request.BringIn { from = c.with, dropped = ws.changes.unticked, expected = List.length c.changes.edits })
                                m

                        Nothing ->
                            ( m, Cmd.none )
                )
                model

        AskRevert i ->
            editChanges
                (\c ->
                    { c
                        | confirmRevert = Maybe.map (\own -> forEdit i own.neededBy) c.own
                        , error = Nothing
                    }
                )
                model

        CancelRevert ->
            editChanges (\c -> { c | confirmRevert = Nothing }) model

        ConfirmRevert ->
            onCurrent
                (\db _ ws m ->
                    case ( ws.changes.confirmRevert, ws.changes.own ) of
                        ( Just indexes, Just own ) ->
                            ask db
                                (PApply AfterRevert)
                                (Request.Revert { indexes = indexes, expected = List.length own.edits })
                                m

                        _ ->
                            ( m, Cmd.none )
                )
                model

        CopyLog log ->
            send (PDeliver "Copied the change log.") (Request.Copy (changeLogMarkdown log)) model


delivered : Request.Delivery -> String
delivered how =
    case how of
        Request.ToClipboard ->
            "Copied"

        Request.Download ->
            "Downloaded"


{-| Asks for the schema's example again, with a part of its state changed -}
onExample : (ExampleState -> ExampleState) -> Model -> ( Model, Cmd Msg )
onExample f =
    onCurrent
        (\db p ws model ->
            case ws.schema of
                Just page ->
                    loadExample db p.seed (f page.example) model

                Nothing ->
                    ( model, Cmd.none )
        )
