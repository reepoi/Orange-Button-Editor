module Main exposing (main)

{-| The editor: workspaces, each with a list of schemas on the left and the selected
schema on the right (design doc, Workspace UI). The Edit toggle turns the detail
view's fields into inputs in the same layout (design doc, Workspace UI, Editing).
-}

import Browser
import Browser.Dom as Dom
import Browser.Navigation as Nav
import Dict exposing (Dict)
import Edit exposing (Edit, Relation(..))
import Element exposing (..)
import Element.Background as Background
import Element.Border as Border
import Element.Events as Events
import Element.Font as Font
import Element.Input as Input
import File exposing (File)
import File.Select
import Html
import Html.Attributes
import Html.Events
import Json.Decode as D
import Json.Encode as E
import Ports
import Random
import Route exposing (Params, Route(..), SchemaTab(..), Source(..))
import Search
import Set exposing (Set)
import Svg
import Svg.Attributes as SA
import Task
import Taxonomy as T
import Time
import Url exposing (Url)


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



-- MODEL


{-| Everything the app knows. What a tab shows and holds is in the tab, never here, so tabs
cannot mix. -}
type alias Model =
    { key : Nav.Key
    , page : Page

    -- by database name, which is also the tabs' order
    , tabs : Dict String Tab
    , nextId : Int
    , pending : Dict Int Purpose
    , nextLocal : Int
    , dialog : Maybe Dialog
    , gitHub : GitHubInfo
    , startForm : SourceForm
    , editing : Bool
    , exportMenu : Bool
    , status : Maybe String
    , error : Maybe String
    }


{-| What is on screen: the start screen, or the tab of a database -}
type Page
    = Start
    | OnTab String


{-| A tab: a taxonomy file from one source, and where the person is in it. The params are the
URL's while the tab is on screen, and are kept while it is not, so it returns to where it
was left (design doc, Workspaces). -}
type alias Tab =
    { source : Source
    , title : String
    , params : Params
    , file : TabFile
    }


{-| Each tab loads its own file, so one never waits for another -}
type TabFile
    = Loading
    | CouldNotOpen String
    | Open Workspace


{-| An open file: what is known of it as a whole, and one part for each panel -}
type alias Workspace =
    { saved : SavedState
    , history : { undo : Int, redo : Int }
    , problems : Dict String (List T.Problem)
    , overview : Maybe Overview
    , list : ListPage

    -- the schema the params select
    , schema : Maybe SchemaPage
    , changes : ChangesPage
    }


{-| Where the file is on GitHub: the commit it was opened from or last saved as, the branch it
is on and the pull request it is of -}
type alias SavedState =
    { origin : Maybe { commit : String, path : String }
    , branch : Maybe { repo : String, branch : String }
    , pull : Maybe PullInfo
    , baseUnreadable : Bool
    }


{-| Who is signed in, and what GitHub said about the taxonomy repository, each asked for once -}
type alias GitHubInfo =
    { taxonomyRepo : String
    , user : Maybe { login : String, name : String }
    , forks : Maybe (List Fork)
    , refs : Dict String { branches : List String, tags : List String }
    , pulls : Maybe (Result String (List PullSummary))
    }


{-| A pull request, as its bar shows it (design doc, GitHub integration, Pull requests).
mergeable is Nothing while GitHub is still working it out. canMerge is whether the person
signed in can push to the repository, which merging needs. -}
type alias PullInfo =
    { repo : String
    , number : Int
    , title : String
    , url : String
    , author : String
    , state : String
    , mergeable : Maybe Bool
    , mergeableState : String
    , canMerge : Bool
    , baseRef : String
    , headRepo : String
    , headRef : String
    , headSha : String
    }


pullInfoDecoder : D.Decoder PullInfo
pullInfoDecoder =
    D.succeed PullInfo
        |> andMap (D.field "repo" D.string)
        |> andMap (D.field "number" D.int)
        |> andMap (D.field "title" D.string)
        |> andMap (D.field "url" D.string)
        |> andMap (D.field "author" D.string)
        |> andMap (D.field "state" D.string)
        |> andMap (D.field "mergeable" (D.nullable D.bool))
        |> andMap (D.field "mergeableState" D.string)
        |> andMap (D.field "canMerge" D.bool)
        |> andMap (D.field "baseRef" D.string)
        |> andMap (D.field "headRepo" D.string)
        |> andMap (D.field "headRef" D.string)
        |> andMap (D.field "headSha" D.string)


andMap : D.Decoder a -> D.Decoder (a -> b) -> D.Decoder b
andMap =
    D.map2 (|>)


{-| An open pull request of the taxonomy repository, as the start screen lists it -}
type alias PullSummary =
    { number : Int, title : String, author : String, head : String, draft : Bool }


{-| A workspace's changes since it was opened (design doc, Diff): the edits, the indexes of
the edits each depends on, and the change log -}
type alias Changes =
    { edits : List D.Value
    , dependencies : List (List Int)
    , log : List String
    }


{-| The choices of the Changes view's Compare with -}
type CompareChoice
    = CompareSource
    | CompareWith Source
    | CompareOther


{-| What a pending request is for. A response whose request is no longer pending (the user
moved on) is dropped. A request about a tab names it, and its answer goes to that tab, on
screen or not: nothing in an answer depends on what is on screen when it comes.
-}
type Purpose
    = InTab String TabPurpose
    | PClose
    | PDeliver String
    | PSignIn
    | PSignOut
    | PForks
    | PRefs String
    | PPulls


type TabPurpose
    = POpen
    | PListCount
    | PListPage
    | PListRefresh
    | PListMembers String
    | POverview
    | PHeader
    | PReferences
    | PPrimitives
    | PEnumConsts
    | PUsers String
    | PExample
    | PDefinition
    | PApply After
    | PChanges
    | PCompare Source
    | PSuggest SuggestFor
    | PSuggestMore SuggestFor
    | PDialogUsers
    | PSave { onto : Bool }
    | POpenPull
    | PPull
    | PPullAction
    | PRename


{-| What the overview counts: each schema's kind by name, so the warnings can be told by kind
too, and how many are deprecated -}
type alias Overview =
    { kinds : Dict String String
    , deprecated : Int
    }


overviewSql : String
overviewSql =
    "SELECT name, kind, deprecated FROM schema"


{-| What to do once an edit is applied, or where to show why it was not. The ones made in a
schema's own fields and forms name the schema, which may have been left since. -}
type After
    = AfterDraft String String
    | AfterNewEnumConst String String
    | AfterPicker String
    | AfterConstraint String
    | AfterRename String
    | AfterDelete
    | AfterCreate String
    | AfterPlain
    | AfterRevert
    | AfterBringIn


type SuggestFor
    = ForPicker
    | ForNew
    | ForSearch String


{-| A field being edited. Its text is kept until the edit is applied; a rejected edit keeps
it, with the error, until the user fixes or reverts it. -}
type alias Draft =
    { text : String
    , error : Maybe String
    }


type Field
    = FDescription
    | FUsageTips
    | FEnumConstTitle String String
    | FEnumConstDescription String String
    | FNewConst String
    | FNewTitle String
    | FNewDescription String
    | FPattern String


fieldKey : Field -> String
fieldKey field =
    case field of
        FDescription ->
            "description"

        FUsageTips ->
            "usage_tips"

        FEnumConstTitle f c ->
            "enum-const-title " ++ f ++ " " ++ c

        FEnumConstDescription f c ->
            "enum-const-description " ++ f ++ " " ++ c

        FNewConst f ->
            "new-const " ++ f

        FNewTitle f ->
            "new-title " ++ f

        FNewDescription f ->
            "new-description " ++ f

        FPattern prop ->
            "pattern " ++ prop


{-| Choosing a schema to refer to: only kinds allowed_reference permits are offered -}
type alias Picker =
    { relation : Relation
    , text : String
    , suggestions : List ( String, String )
    , next : Maybe SuggestCursor
    , error : Maybe String
    }


{-| Where the next page of suggestions starts: the (later, name) the last one ended with.
Nothing when there are no more, or while the next page loads. -}
type alias SuggestCursor =
    ( Int, String )


{-| Adding a constraint to one of an item type's own enumeration constants -}
type alias ConstraintForm =
    { field : String
    , const : String
    , prop : String
    , format : Maybe String
    , pattern : String
    , error : Maybe String
    }


{-| The dialogs. One about a tab names it, and acts on that one. -}
type Dialog
    = RenameDialog { db : String, name : String, kind : String, text : String, users : Maybe (List T.User), error : Maybe String }
    | DeleteDialog { db : String, name : String, users : Maybe (List T.User), error : Maybe String }
    | NewDialog NewSchema
    | CloseWorkspaceDialog { db : String, title : String, changes : Int }
    | SignInDialog { token : String, progress : Progress, andThen : Maybe Msg }
    | SaveDialog SaveForm
    | SavedDialog { db : String, repo : String, branch : String, url : String, message : String, theirs : Int }
    | PullDialog { db : String, title : String, progress : Progress }
    | ReviewDialog { db : String, event : String, body : String, progress : Progress }
    | MergeDialog { db : String, progress : Progress }


{-| How sending a dialog's form to GitHub is going -}
type Progress
    = NotSent
    | Sending
    | Refused String


{-| Saving a workspace to GitHub: a commit on the branch it is on (onto), or on a new branch
(design doc, GitHub integration, Saving). No pull request is opened; that is a step of its
own. -}
type alias SaveForm =
    { db : String
    , onto : Bool
    , branch : String
    , message : String
    , progress : Progress
    }


{-| A GitHub source as the start screen and Compare with take it: owner, repository and ref,
each with a dropdown of suggestions while it has the focus. typed is False until the person
types, so a field shows every suggestion when it is entered, not only the one it holds. -}
type alias SourceForm =
    { owner : String
    , repo : String
    , ref : String
    , open : Maybe SourceField
    , typed : Bool
    , index : Int
    }


{-| Which source form a message is about: the start screen's, which opens what it names, or
Compare with's in the tab on screen, which compares with it -}
type FormPlace
    = StartForm
    | CompareForm


type SourceField
    = OwnerField
    | RepoField
    | RefField


{-| A fork of the taxonomy repository, from GitHub's list of its forks -}
type alias Fork =
    { owner : String, repo : String, defaultBranch : String }


type alias NewSchema =
    { db : String
    , kind : String
    , name : String
    , children : List String
    , query : String
    , suggestions : List ( String, String )
    , next : Maybe SuggestCursor
    , itemsAre : Relation

    -- an item type's first primitive, which it needs unless it composes another
    , primitive : Maybe String
    , error : Maybe String
    }


type alias Crumb =
    { label : String
    , q : String
    , selected : Maybe String
    }


{-| The left panel: the search, the rows it found, and the objects and arrays opened in them,
by path from a row -}
type alias ListPage =
    { searchBox : Search.Box
    , completions : List ( String, String )
    , completionIndex : Int
    , trail : List Crumb
    , compiled : Search.Compiled
    , rows : List T.ListRow
    , count : Maybe Int
    , state : ListState
    , open : Set (List String)
    , members : Dict String (List T.ListRow)
    }


{-| What the rows are waiting for. Those on screen stay until the answer comes: a new search's
first page, the next page, or the same rows again after an edit. -}
type ListState
    = Ready
    | Replacing
    | Extending
    | Refreshing
    | ListFailed String


{-| The right panel's schema. Selecting another makes a new one, so no draft, form or answer
of one schema is left for the next. -}
type alias SchemaPage =
    { name : String
    , header : Header
    , references : List T.Reference
    , primitives : List T.Primitive
    , enumConsts : List T.EnumConst
    , usedBy : UsedByState
    , example : ExampleState
    , definition : DefinitionState
    , drafts : Dict String Draft

    -- drafts whose edit went in, by key and text: they stay on screen until the schema has
    -- reloaded with them, so the old value never shows in between
    , settling : List ( String, String )
    , picker : Maybe Picker
    , constraintForm : Maybe ConstraintForm

    -- per primitive, whether enumeration or another format was chosen while it has no constant
    , enumerationChosen : Dict String Bool
    }


type Header
    = Asking
    | NoSuchSchema
    | Found T.Header


{-| The Changes view: the workspace's own changes since it was opened, and what it is compared
with -}
type alias ChangesPage =
    { own : Maybe Changes
    , changed : List String
    , unsaved : Int
    , error : Maybe String
    , confirmRevert : Maybe (List Int)
    , showEdits : Bool
    , compared : Maybe { with : Source, changes : Changes }
    , compareError : Maybe String
    , unticked : List Int
    , compareOther : Bool
    , compareForm : SourceForm
    }


type alias UsedByState =
    { root : Maybe String
    , users : Dict String (List T.User)
    , open : Set String
    }


type alias ExampleState =
    { for : Maybe ( String, Int, Int )
    , depth : Int
    , opened : List (List String)
    , value : Maybe T.Json
    , collapsed : Dict (List String) String
    , error : Maybe String
    }


{-| The OpenAPI tab: the selected schema as the file writes it, with the elements it refers
to resolved in place, as lines of code and comment
-}
type alias DefinitionState =
    { for : Maybe String
    , lines : List DefinitionLine
    , error : Maybe String

    -- the long descriptions opened, by line: the others are folded to one line
    , unfolded : Set Int
    }


type alias DefinitionLine =
    { code : String, comment : String, link : Maybe LineLink }


{-| A member's key drills into it as a member of its object; a $ref goes to its schema
-}
type LineLink
    = DrillIn String
    | GoTo String


emptyUsedBy : UsedByState
emptyUsedBy =
    { root = Nothing, users = Dict.empty, open = Set.empty }


emptyExample : ExampleState
emptyExample =
    { for = Nothing, depth = 2, opened = [], value = Nothing, collapsed = Dict.empty, error = Nothing }


emptyDefinition : DefinitionState
emptyDefinition =
    { for = Nothing, lines = [], error = Nothing, unfolded = Set.empty }


taxonomyRepoOf : D.Value -> String
taxonomyRepoOf flags =
    D.decodeValue (D.field "taxonomyRepo" D.string) flags |> Result.withDefault "reepoi/Orange-Button-Taxonomy"


defaultParams : Params
defaultParams =
    { q = "", selected = Nothing, tab = Details, seed = 1, changes = False, compare = Nothing }


emptySourceForm : String -> String -> SourceForm
emptySourceForm taxonomyRepo ref =
    case String.split "/" taxonomyRepo of
        [ owner, repo ] ->
            { owner = owner, repo = repo, ref = ref, open = Nothing, typed = False, index = 0 }

        _ ->
            { owner = "", repo = "", ref = ref, open = Nothing, typed = False, index = 0 }


emptyList : ListPage
emptyList =
    { searchBox = { pills = [], input = "" }
    , completions = []
    , completionIndex = 0
    , trail = []
    , compiled = { where_ = "1", params = [] }
    , rows = []
    , count = Nothing
    , state = Ready
    , open = Set.empty
    , members = Dict.empty
    }


schemaPage : String -> SchemaPage
schemaPage name =
    { name = name
    , header = Asking
    , references = []
    , primitives = []
    , enumConsts = []
    , usedBy = emptyUsedBy
    , example = emptyExample
    , definition = emptyDefinition
    , drafts = Dict.empty
    , settling = []
    , picker = Nothing
    , constraintForm = Nothing
    , enumerationChosen = Dict.empty
    }


emptyChanges : String -> ChangesPage
emptyChanges taxonomyRepo =
    { own = Nothing
    , changed = []
    , unsaved = 0
    , error = Nothing
    , confirmRevert = Nothing
    , showEdits = False
    , compared = Nothing
    , compareError = Nothing
    , unticked = []
    , compareOther = False
    , compareForm = emptySourceForm taxonomyRepo ""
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

            -- kept by the bridge across a reload
            , user =
                D.decodeValue (D.field "gitHub" (D.map2 (\l n -> { login = l, name = n }) (D.field "login" D.string) (D.field "name" D.string))) flags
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


-- TABS


{-| The tab on screen -}
currentTab : Model -> Maybe ( String, Tab )
currentTab model =
    case model.page of
        OnTab db ->
            Dict.get db model.tabs |> Maybe.map (Tuple.pair db)

        Start ->
            Nothing


currentWorkspace : Model -> Maybe Workspace
currentWorkspace model =
    currentTab model |> Maybe.andThen (Tuple.second >> workspaceOf)


{-| The schema on screen -}
currentSchema : Model -> Maybe SchemaPage
currentSchema model =
    currentWorkspace model |> Maybe.andThen .schema


workspaceOf : Tab -> Maybe Workspace
workspaceOf tab =
    case tab.file of
        Open ws ->
            Just ws

        _ ->
            Nothing


workspaceIn : String -> Model -> Maybe Workspace
workspaceIn db model =
    Dict.get db model.tabs |> Maybe.andThen workspaceOf


headerOf : SchemaPage -> Maybe T.Header
headerOf page =
    case page.header of
        Found header ->
            Just header

        _ ->
            Nothing


{-| Does something with the open workspace on screen, given its database and params -}
onCurrent : (String -> Params -> Workspace -> Model -> ( Model, Cmd Msg )) -> Model -> ( Model, Cmd Msg )
onCurrent f model =
    case currentTab model of
        Just ( db, tab ) ->
            case tab.file of
                Open ws ->
                    f db tab.params ws model

                _ ->
                    ( model, Cmd.none )

        Nothing ->
            ( model, Cmd.none )


{-| The same, with the schema shown and its header, once that has loaded -}
onHeader : (String -> SchemaPage -> T.Header -> Model -> ( Model, Cmd Msg )) -> Model -> ( Model, Cmd Msg )
onHeader f =
    onCurrent
        (\db _ ws model ->
            case ws.schema |> Maybe.andThen (\page -> headerOf page |> Maybe.map (Tuple.pair page)) of
                Just ( page, header ) ->
                    f db page header model

                Nothing ->
                    ( model, Cmd.none )
        )


setTab : String -> (Tab -> Tab) -> Model -> Model
setTab db f model =
    { model | tabs = Dict.update db (Maybe.map f) model.tabs }


setWorkspace : String -> (Workspace -> Workspace) -> Model -> Model
setWorkspace db f =
    setTab db
        (\tab ->
            case tab.file of
                Open ws ->
                    { tab | file = Open (f ws) }

                _ ->
                    tab
        )


setList : String -> (ListPage -> ListPage) -> Model -> Model
setList db f =
    setWorkspace db (\ws -> { ws | list = f ws.list })


setSchema : String -> (SchemaPage -> SchemaPage) -> Model -> Model
setSchema db f =
    setWorkspace db (\ws -> { ws | schema = Maybe.map f ws.schema })


setChanges : String -> (ChangesPage -> ChangesPage) -> Model -> Model
setChanges db f =
    setWorkspace db (\ws -> { ws | changes = f ws.changes })


setSaved : String -> (SavedState -> SavedState) -> Model -> Model
setSaved db f =
    setWorkspace db (\ws -> { ws | saved = f ws.saved })


{-| The setters for what is on screen, as a message's whole effect -}
editList : (ListPage -> ListPage) -> Model -> ( Model, Cmd Msg )
editList f =
    onCurrent (\db _ _ model -> ( setList db f model, Cmd.none ))


editSchema : (SchemaPage -> SchemaPage) -> Model -> ( Model, Cmd Msg )
editSchema f =
    onCurrent (\db _ _ model -> ( setSchema db f model, Cmd.none ))


editChanges : (ChangesPage -> ChangesPage) -> Model -> ( Model, Cmd Msg )
editChanges f =
    onCurrent (\db _ _ model -> ( setChanges db f model, Cmd.none ))


{-| The URL of a source's tab: where it was left, when it is open -}
tabUrl : Model -> Source -> String
tabUrl model source =
    Dict.get (Route.dbName source) model.tabs
        |> Maybe.map .params
        |> Maybe.withDefault defaultParams
        |> InWorkspace source
        |> Route.toString


sourceForm : FormPlace -> Model -> SourceForm
sourceForm place model =
    case ( place, currentWorkspace model ) of
        ( CompareForm, Just ws ) ->
            ws.changes.compareForm

        _ ->
            model.startForm


setSourceForm : FormPlace -> SourceForm -> Model -> Model
setSourceForm place f model =
    case ( place, model.page ) of
        ( CompareForm, OnTab db ) ->
            setChanges db (\c -> { c | compareForm = f }) model

        _ ->
            { model | startForm = f }



-- REQUESTS


send : Purpose -> List ( String, E.Value ) -> Model -> ( Model, Cmd Msg )
send purpose fields model =
    ( { model | nextId = model.nextId + 1, pending = Dict.insert model.nextId purpose model.pending }
    , Ports.toBridge (E.object (( "id", E.int model.nextId ) :: fields))
    )


{-| A request about a tab, whose answer goes to it -}
ask : String -> TabPurpose -> String -> List ( String, E.Value ) -> Model -> ( Model, Cmd Msg )
ask db purpose tag fields =
    send (InTab db purpose) (( "tag", E.string tag ) :: ( "db", E.string db ) :: fields)


query : TabPurpose -> String -> String -> List E.Value -> Model -> ( Model, Cmd Msg )
query purpose db sql params =
    ask db purpose "Query" [ ( "sql", E.string sql ), ( "params", E.list identity params ) ]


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



setSourceField : SourceField -> String -> SourceForm -> SourceForm
setSourceField field value f =
    case field of
        OwnerField ->
            { f | owner = value }

        RepoField ->
            { f | repo = value }

        RefField ->
            { f | ref = value }


{-| The taxonomy repository's forks, asked for once, when an owner or repository field is
first entered -}
loadForks : Model -> ( Model, Cmd Msg )
loadForks model =
    if model.gitHub.forks /= Nothing || List.member PForks (Dict.values model.pending) then
        ( model, Cmd.none )

    else
        send PForks [ ( "tag", E.string "Forks" ) ] model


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
        send (PRefs key) [ ( "tag", E.string "Refs" ), ( "owner", E.string (String.trim owner) ), ( "repo", E.string (String.trim repo) ) ] model


taxonomyOwnerAndName : GitHubInfo -> ( String, String )
taxonomyOwnerAndName gitHub =
    case String.split "/" gitHub.taxonomyRepo of
        [ owner, repo ] ->
            ( owner, repo )

        _ ->
            ( gitHub.taxonomyRepo, "" )


{-| A fork's default branch, from the list of forks; main for the taxonomy repository -}
defaultBranchOf : GitHubInfo -> String -> String -> Maybe String
defaultBranchOf gitHub owner repo =
    let
        same a b =
            String.toLower a == String.toLower b
    in
    if same (owner ++ "/" ++ repo) gitHub.taxonomyRepo then
        Dict.get (owner ++ "/" ++ repo) gitHub.refs |> Maybe.andThen (.branches >> List.head) |> Maybe.withDefault "main" |> Just

    else
        Maybe.withDefault [] gitHub.forks
            |> List.filter (\fk -> same fk.owner owner && same fk.repo repo)
            |> List.head
            |> Maybe.map .defaultBranch


{-| What a field suggests, with a note on each: for the owner, the taxonomy repository's
owner, the person signed in and the owners of its forks; for the repository, the taxonomy
repository or the owner's fork of it; for the ref, the repository's branches, its default
first, then its tags. Once the person types, only the ones holding what they typed. -}
sourceSuggestions : GitHubInfo -> SourceForm -> SourceField -> List ( String, String )
sourceSuggestions gitHub f field =
    let
        ( taxoOwner, taxoName ) =
            taxonomyOwnerAndName gitHub

        same a b =
            String.toLower a == String.toLower b

        forks =
            Maybe.withDefault [] gitHub.forks

        all =
            case field of
                OwnerField ->
                    ([ ( taxoOwner, "the taxonomy repository" ) ]
                        ++ (case gitHub.user of
                                Just user ->
                                    [ ( user.login, "you" ) ]

                                Nothing ->
                                    []
                           )
                        ++ List.map (\fk -> ( fk.owner, "has a fork" )) forks
                    )
                        |> uniqueBy (Tuple.first >> String.toLower)

                RepoField ->
                    (if same f.owner taxoOwner then
                        [ ( taxoName, "the taxonomy repository" ) ]

                     else
                        []
                    )
                        ++ (forks |> List.filter (\fk -> same fk.owner f.owner) |> List.map (\fk -> ( fk.repo, "fork of " ++ gitHub.taxonomyRepo )))

                RefField ->
                    case Dict.get (String.trim f.owner ++ "/" ++ String.trim f.repo) gitHub.refs of
                        Just r ->
                            List.indexedMap
                                (\i b ->
                                    ( b
                                    , if i == 0 then
                                        "default branch"

                                      else
                                        "branch"
                                    )
                                )
                                r.branches
                                ++ List.map (\t -> ( t, "tag" )) r.tags

                        Nothing ->
                            []

        typedText =
            String.toLower (String.trim (sourceFieldValue field f))
    in
    if f.typed then
        List.filter (\( v, _ ) -> String.contains typedText (String.toLower v)) all

    else
        all


{-| The suggestions a field's dropdown shows: none while it does not have the focus, and none
once what was typed is the one thing it suggests -}
shownSuggestions : GitHubInfo -> SourceForm -> SourceField -> List ( String, String )
shownSuggestions gitHub f field =
    let
        all =
            sourceSuggestions gitHub f field |> List.take 50
    in
    if f.open /= Just field || (f.typed && List.map Tuple.first all == [ String.trim (sourceFieldValue field f) ]) then
        []

    else
        all


sourceFieldValue : SourceField -> SourceForm -> String
sourceFieldValue field f =
    case field of
        OwnerField ->
            f.owner

        RepoField ->
            f.repo

        RefField ->
            f.ref


uniqueBy : (a -> comparable) -> List a -> List a
uniqueBy key xs =
    List.foldl
        (\x ( seen, out ) ->
            if Set.member (key x) seen then
                ( seen, out )

            else
                ( Set.insert (key x) seen, x :: out )
        )
        ( Set.empty, [] )
        xs
        |> Tuple.second
        |> List.reverse


{-| What a link to GitHub names, as people share branches and pull requests:
https://github.com/{owner}/{repo}, with /tree/{ref} or not, or /pull/{n} -}
type GitHubLink
    = RepoLink String String (Maybe String)
    | PullLink String String Int


gitHubLink : String -> Maybe GitHubLink
gitHubLink text =
    let
        bare =
            String.trim text
                |> dropPrefix "https://"
                |> dropPrefix "http://"
                |> dropPrefix "www."
    in
    if String.startsWith "github.com/" bare then
        case List.filter ((/=) "") (String.split "/" (String.dropLeft (String.length "github.com/") bare)) of
            owner :: repo :: rest ->
                let
                    name =
                        if String.endsWith ".git" repo then
                            String.dropRight 4 repo

                        else
                            repo
                in
                case rest of
                    "tree" :: (_ :: _ as ref) ->
                        Just (RepoLink owner name (Just (String.join "/" ref)))

                    "pull" :: n :: _ ->
                        case String.toInt n of
                            Just number ->
                                Just (PullLink owner name number)

                            Nothing ->
                                Just (RepoLink owner name Nothing)

                    _ ->
                        Just (RepoLink owner name Nothing)

            _ ->
                Nothing

    else
        Nothing


dropPrefix : String -> String -> String
dropPrefix prefix s =
    if String.startsWith prefix s then
        String.dropLeft (String.length prefix) s

    else
        s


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


{-| A workspace's title in its tab: main, or owner:branch for a fork (design doc, Workspaces) -}
gitHubTitle : GitHubInfo -> { owner : String, repo : String, ref : String } -> String
gitHubTitle gitHub g =
    if g.owner ++ "/" ++ g.repo == gitHub.taxonomyRepo then
        g.ref

    else if Just g.repo == List.head (List.drop 1 (String.split "/" gitHub.taxonomyRepo)) then
        g.owner ++ ":" ++ g.ref

    else
        g.owner ++ "/" ++ g.repo ++ ":" ++ g.ref


sourceTitle : GitHubInfo -> Source -> String
sourceTitle gitHub source =
    case source of
        GitHub g ->
            gitHubTitle gitHub g

        Pull g ->
            (if g.owner ++ "/" ++ g.repo == gitHub.taxonomyRepo then
                ""

             else
                g.owner ++ "/" ++ g.repo
            )
                ++ "#"
                ++ String.fromInt g.number

        Bundled ->
            "Master-OB-OpenAPI.yaml"

        _ ->
            ""


{-| Drops a tab, here and in the bridge, which discards its file even when still loading. What
was asked for it is forgotten. -}
dropTab : String -> Model -> ( Model, Cmd Msg )
dropTab db model =
    send PClose
        [ ( "tag", E.string "Close" ), ( "db", E.string db ) ]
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
openTab : Source -> String -> Params -> E.Value -> Model -> ( Model, Cmd Msg )
openTab source title params sourceValue model =
    let
        db =
            Route.dbName source
    in
    ask db
        POpen
        "Open"
        [ ( "source", sourceValue ) ]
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
                        openTab source (sourceTitle model.gitHub source) p (bridgeSource source) shown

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
        compiled =
            Search.compile (known db model) (Search.parse q)
    in
    -- the rows and count on screen stay until the new ones arrive, so typing does not flash
    ( model
        |> forget db (\p -> List.member p [ PListPage, PListCount, PListRefresh ])
        |> setList db (\l -> { l | compiled = compiled, state = Replacing })
    , Cmd.none
    )
        |> andThen (query PListCount db (T.countSql compiled.where_) compiled.params)
        |> andThen (query PListPage db (T.pageSql compiled.where_ T.pageSize) (compiled.params ++ [ E.string "" ]))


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
                            |> query PListPage db (T.pageSql l.compiled.where_ T.pageSize) (l.compiled.params ++ [ E.string last.name ])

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
            query POverview db overviewSql [] model

        Just name ->
            query PHeader db T.headerSql [ E.string name ] model
                |> andThen (query PReferences db T.referencesSql [ E.string name ])
                |> andThen (query PPrimitives db T.primitivesSql [ E.string name ])
                |> andThen (query PEnumConsts db T.enumConstsSql [ E.string name ])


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
                    |> query (PUsers page.name) db T.usersSql [ E.string page.name ]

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
                    "Example"
                    [ ( "schema", E.string page.name )
                    , ( "seed", E.int seed )
                    , ( "depth", E.int example.depth )
                    , ( "open", E.list (E.list E.string) example.opened )
                    ]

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
        |> ask db PDefinition "Definition" [ ( "schema", E.string page.name ) ]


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
                |> setList db (\l -> { l | compiled = Search.compile (known db model) (Search.parse p.q) })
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
                |> query PListCount db (T.countSql list.compiled.where_) list.compiled.params
                |> andThen
                    (query PListRefresh
                        db
                        (T.pageSql list.compiled.where_ (max T.pageSize (List.length list.rows)))
                        (list.compiled.params ++ [ E.string "" ])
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
            (\name -> andThen (query (PListMembers name) db T.membersSql [ E.string name ]))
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


known : String -> Model -> Search.Known
known db model =
    case workspaceIn db model of
        Just ws ->
            { problems = Dict.keys ws.problems, changed = ws.changes.changed }

        Nothing ->
            { problems = [], changed = [] }


requestChanges : String -> Model -> ( Model, Cmd Msg )
requestChanges db model =
    ask db PChanges "Changes" [] (forget db ((==) PChanges) model)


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
                        "Compare"
                        [ ( "otherDb", E.string (Route.dbName other) ), ( "source", bridgeSource other ) ]
                        (forget db isCompare model)

                _ ->
                    ( model, Cmd.none )

        _ ->
            ( model, Cmd.none )


applyEdit : String -> After -> Edit -> Model -> ( Model, Cmd Msg )
applyEdit db after edit =
    ask db (PApply after) "Apply" [ ( "edit", Edit.encode edit ) ]


suggest : SuggestFor -> String -> String -> Relation -> String -> String -> Model -> ( Model, Cmd Msg )
suggest for db parentKind relation self text model =
    -- a new text: answers for the old one are no use
    forget db (\p -> p == PSuggest for || p == PSuggestMore for) model
        |> suggestPage (PSuggest for) db parentKind relation self text ( -1, "" )


{-| A page of suggestions: the first (PSuggest: a new text, whose answer replaces the list), or
the one after a cursor (PSuggestMore: appended as the list scrolls) -}
suggestPage : TabPurpose -> String -> String -> Relation -> String -> String -> SuggestCursor -> Model -> ( Model, Cmd Msg )
suggestPage purpose db parentKind relation self text ( later, name ) =
    query purpose
        db
        T.suggestSql
        [ Search.likePrefix text
        , E.string parentKind
        , E.string (Edit.relationToString relation)
        , Search.like text
        , E.string self
        , Search.likePrefix text
        , E.int later
        , E.string name
        ]


{-| A page of suggestions arrived: it replaces the list, or extends it as it scrolls. A full
page means there may be more, starting after its last row. -}
suggestionsArrived : String -> SuggestFor -> Bool -> D.Value -> Model -> Model
suggestionsArrived db for append value model =
    let
        rows =
            rowsOf (D.map3 (\n k l -> ( n, k, l )) (D.field "name" D.string) (D.field "kind" D.string) (D.field "later" D.int)) value

        found =
            List.map (\( n, k, _ ) -> ( n, k )) rows

        next =
            if List.length rows < T.suggestPageSize then
                Nothing

            else
                List.reverse rows |> List.head |> Maybe.map (\( n, _, l ) -> ( l, n ))

        extend old new =
            if append then
                old ++ new

            else
                new
    in
    case for of
        ForSearch prefix ->
            -- one page, so its rows say nothing of where a next one starts
            let
                names =
                    rowsOf (D.map2 (\n k -> ( prefix ++ n, kindLabel k )) (D.field "name" D.string) (D.field "kind" D.string)) value
            in
            setList db (\l -> { l | completions = names, completionIndex = 0 }) model

        ForPicker ->
            setSchema db (\s -> { s | picker = Maybe.map (\p -> { p | suggestions = extend p.suggestions found, next = next }) s.picker }) model

        ForNew ->
            setNew
                (\d ->
                    if d.db == db then
                        { d | suggestions = extend d.suggestions (List.filter (\( n, _ ) -> not (List.member n d.children)) found), next = next }

                    else
                        d
                )
                model


{-| The next page when a list of suggestions is scrolled near its end -}
moreSuggestions : SuggestFor -> Scroll -> Model -> ( Model, Cmd Msg )
moreSuggestions for s model =
    if s.top + s.client < s.height - 100 then
        ( model, Cmd.none )

    else
        case ( for, model.dialog ) of
            ( ForPicker, _ ) ->
                onHeader
                    (\db page header m ->
                        case page.picker |> Maybe.andThen (\p -> p.next |> Maybe.map (Tuple.pair p)) of
                            Just ( picker, after ) ->
                                setSchema db (\x -> { x | picker = Just { picker | next = Nothing } }) m
                                    |> suggestPage (PSuggestMore for) db header.kind picker.relation header.name picker.text after

                            Nothing ->
                                ( m, Cmd.none )
                    )
                    model

            ( ForNew, Just (NewDialog d) ) ->
                case ( d.next, newRelation d ) of
                    ( Just after, Just relation ) ->
                        setNew (\x -> { x | next = Nothing }) model
                            |> suggestPage (PSuggestMore for) d.db d.kind relation "" d.query after

                    _ ->
                        ( model, Cmd.none )

            _ ->
                ( model, Cmd.none )


{-| The search box changed: the URL takes the query, and the word being typed gets its
completions -}
searchUpdated : (Search.Box -> Search.Box) -> Model -> ( Model, Cmd Msg )
searchUpdated change =
    onCurrent
        (\db _ ws model ->
            let
                box =
                    change ws.list.searchBox

                complete completions =
                    setList db (\l -> { l | searchBox = box, trail = [], completionIndex = 0, completions = completions })
                        >> forget db isSearchSuggest
            in
            (case Search.completion (Search.currentWord box.input) of
                Search.Offer found ->
                    ( complete (Search.withoutPresent box.pills found) model, Cmd.none )

                Search.Names prefix text ->
                    -- the ones for the word before stay while they fit, until the answer
                    complete ws.list.completions model
                        |> query (PSuggest (ForSearch prefix)) db T.namesSql [ Search.like text, Search.likePrefix text ]

                _ ->
                    ( complete (blankOffer box) model, Cmd.none )
            )
                |> andThen (setParams False (\p -> { p | q = Search.toQuery box }))
        )


{-| An empty search box offers the filters, but those its pills already use -}
blankOffer : Search.Box -> List ( String, String )
blankOffer box =
    if String.trim box.input == "" then
        Search.offerable box.pills

    else
        []


{-| The completions that still fit the word being typed: an answer for an earlier word
shows only while it still fits, until the answer for this one arrives -}
visibleCompletions : ListPage -> List ( String, String )
visibleCompletions l =
    let
        word =
            String.toLower (Search.currentWord l.searchBox.input)
    in
    if String.trim l.searchBox.input == "" then
        -- the filters an empty box offers (blankOffer)
        l.completions

    else if word == "" then
        []

    else
        List.filter (\( chosen, _ ) -> String.contains word (String.toLower chosen)) l.completions


{-| A source as the bridge reads it; null for a file from disk, which cannot be read again -}
bridgeSource : Source -> E.Value
bridgeSource source =
    case source of
        Bundled ->
            E.object [ ( "kind", E.string "bundled" ) ]

        Local _ ->
            E.null

        GitHub g ->
            E.object [ ( "kind", E.string "github" ), ( "owner", E.string g.owner ), ( "repo", E.string g.repo ), ( "ref", E.string g.ref ) ]

        Pull g ->
            E.object [ ( "kind", E.string "pull" ), ( "owner", E.string g.owner ), ( "repo", E.string g.repo ), ( "number", E.int g.number ) ]


{-| The edits the one at i needs: it, and every edit it depends on, directly or not -}
withDependencies : List (List Int) -> Int -> List Int
withDependencies deps i =
    let
        depsOf j =
            List.drop j deps |> List.head |> Maybe.withDefault []

        grow set frontier =
            case frontier of
                [] ->
                    set

                j :: rest ->
                    let
                        new =
                            List.filter (\d -> not (Set.member d set)) (depsOf j)
                    in
                    grow (List.foldl Set.insert set new) (rest ++ new)
    in
    grow (Set.singleton i) [ i ] |> Set.toList


{-| The edits that go with the one at i: it, and every edit that depends on those, directly
or not -}
withDependents : List (List Int) -> Int -> List Int
withDependents deps i =
    let
        indexed =
            List.indexedMap Tuple.pair deps

        grow set =
            let
                more =
                    indexed
                        |> List.filter (\( j, ds ) -> not (Set.member j set) && List.any (\d -> Set.member d set) ds)
                        |> List.map Tuple.first
            in
            if List.isEmpty more then
                set

            else
                grow (List.foldl Set.insert set more)
    in
    grow (Set.singleton i) |> Set.toList


{-| The relation new references of a kind use, when it has one choice -}
childRelation : String -> Maybe Relation
childRelation kind =
    case kind of
        "element" ->
            Just AllOf

        "item_type" ->
            Just AllOf

        "array" ->
            Just AllOf

        _ ->
            Nothing


{-| The relation a new schema's references use: for an array, how its items are chosen -}
newRelation : NewSchema -> Maybe Relation
newRelation d =
    if d.kind == "array" then
        Just d.itemsAre

    else
        childRelation d.kind


{-| The primitive a new item type is created with. One that composes an item type has its
primitives already, and declares more on its own page. -}
firstPrimitive : NewSchema -> Maybe String
firstPrimitive d =
    if d.kind == "item_type" && List.isEmpty d.children then
        d.primitive

    else
        Nothing


{-| The taxonomy repository's open pull requests, for the start screen: asked for once a
page load -}
loadPulls : Model -> ( Model, Cmd Msg )
loadPulls model =
    if model.gitHub.pulls /= Nothing || List.member PPulls (Dict.values model.pending) then
        ( model, Cmd.none )

    else
        send PPulls [ ( "tag", E.string "Pulls" ) ] model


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
                (send (InTab to PRename) [ ( "tag", E.string "Rename" ), ( "db", E.string db ), ( "to", E.string to ) ])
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
                , dialog =
                    Maybe.map
                        (\d ->
                            if dialogDb d == Just from then
                                setDialogDb to d

                            else
                                d
                        )
                        model.dialog
            }

        Nothing ->
            model


{-| The pull request bar's facts, asked for again: after signing in, which tells whether
one can merge, and on Refresh -}
refreshPull : String -> Model -> ( Model, Cmd Msg )
refreshPull db model =
    case workspaceIn db model |> Maybe.andThen (.saved >> .pull) of
        Just pr ->
            send (InTab db PPull) [ ( "tag", E.string "Pull" ), ( "repo", E.string pr.repo ), ( "number", E.int pr.number ) ] model

        Nothing ->
            ( model, Cmd.none )



-- DIALOGS


{-| The tab a dialog is about -}
dialogDb : Dialog -> Maybe String
dialogDb dialog =
    case dialog of
        RenameDialog d ->
            Just d.db

        DeleteDialog d ->
            Just d.db

        NewDialog d ->
            Just d.db

        CloseWorkspaceDialog d ->
            Just d.db

        SignInDialog _ ->
            Nothing

        SaveDialog d ->
            Just d.db

        SavedDialog d ->
            Just d.db

        PullDialog d ->
            Just d.db

        ReviewDialog d ->
            Just d.db

        MergeDialog d ->
            Just d.db


setDialogDb : String -> Dialog -> Dialog
setDialogDb db dialog =
    case dialog of
        RenameDialog d ->
            RenameDialog { d | db = db }

        DeleteDialog d ->
            DeleteDialog { d | db = db }

        NewDialog d ->
            NewDialog { d | db = db }

        CloseWorkspaceDialog d ->
            CloseWorkspaceDialog { d | db = db }

        SignInDialog _ ->
            dialog

        SaveDialog d ->
            SaveDialog { d | db = db }

        SavedDialog d ->
            SavedDialog { d | db = db }

        PullDialog d ->
            PullDialog { d | db = db }

        ReviewDialog d ->
            ReviewDialog { d | db = db }

        MergeDialog d ->
            MergeDialog { d | db = db }


{-| How sending the dialog's form is going, for the ones that send one to GitHub -}
setProgress : Progress -> Dialog -> Dialog
setProgress progress dialog =
    case dialog of
        SignInDialog d ->
            SignInDialog { d | progress = progress }

        SaveDialog d ->
            SaveDialog { d | progress = progress }

        PullDialog d ->
            PullDialog { d | progress = progress }

        ReviewDialog d ->
            ReviewDialog { d | progress = progress }

        MergeDialog d ->
            MergeDialog { d | progress = progress }

        _ ->
            dialog


editDialog : (Dialog -> Dialog) -> Model -> ( Model, Cmd Msg )
editDialog f model =
    ( { model | dialog = Maybe.map f model.dialog }, Cmd.none )


setNew : (NewSchema -> NewSchema) -> Model -> Model
setNew f model =
    case model.dialog of
        Just (NewDialog d) ->
            { model | dialog = Just (NewDialog (f d)) }

        _ ->
            model


{-| A changed form's last refusal no longer holds; one being sent still is -}
edited : Progress -> Progress
edited progress =
    case progress of
        Refused _ ->
            NotSent

        _ ->
            progress


{-| Changes the save form, whose last refusal no longer holds -}
editSave : (SaveForm -> SaveForm) -> Model -> ( Model, Cmd Msg )
editSave f =
    editDialog
        (\dialog ->
            case dialog of
                SaveDialog d ->
                    SaveDialog (f { d | progress = edited d.progress })

                _ ->
                    dialog
        )


refuse : String -> Model -> ( Model, Cmd Msg )
refuse why =
    editDialog (setProgress (Refused why))


{-| Closes the dialog when it is about this tab: what it asked for is done -}
closeDialogOf : String -> Model -> Model
closeDialogOf db model =
    if Maybe.andThen dialogDb model.dialog == Just db then
        { model | dialog = Nothing }

    else
        model


{-| Opens a dialog that needs GitHub, or asks to sign in first and then does what was asked -}
signedIn : Msg -> (Model -> ( Model, Cmd Msg )) -> Model -> ( Model, Cmd Msg )
signedIn msg go model =
    if model.gitHub.user == Nothing then
        ( { model | dialog = Just (SignInDialog { token = "", progress = NotSent, andThen = Just msg }) }, Cmd.none )

    else
        go model


-- UPDATE


type alias Scroll =
    { top : Float, height : Float, client : Float }


type Msg
    = UrlRequested Browser.UrlRequest
    | UrlChanged Url
    | FromBridge D.Value
    | OpenBundled
    | PickFile
    | CloseWorkspace String
    | OpenAgain String
    | SourceInput FormPlace SourceField String
    | SourceFocus FormPlace SourceField
    | SourceBlur FormPlace
    | SourceKey FormPlace SourceField String
    | SourcePick FormPlace SourceField String
    | SourceSubmit FormPlace
    | OpenSignIn
    | SetToken String
    | SignIn
    | SignOut
    | OpenSave
    | SaveFormAt Time.Posix
    | SetSaveOnto Bool
    | SetSaveBranch String
    | SetSaveMessage String
    | SaveToGitHub
    | OpenPullDialog String
    | SetPullTitle String
    | CreatePull
    | RefreshPull
    | OpenReview String
    | SetReviewBody String
    | SubmitReview
    | OpenMerge
    | MergePull
    | FilePicked File
    | FileRead String String
    | SearchChanged String
    | SearchKey String
    | AcceptCompletion String
    | RemovePill Int
    | CloseCompletions
    | ListScrolled Scroll
    | SuggestionsScrolled SuggestFor Scroll
    | Select String
    | Drill String String
    | SearchFor String
    | GoCrumb Int
    | SetTab SchemaTab
    | ToggleUsers String
    | ToggleListMembers (List String)
    | SearchFocused
    | OpenLevel
    | OpenExampleAt (List String)
    | DeliverDefinition String
    | ToggleFold Int
    | FocusSearch
    | Ignored
    | Shuffle
    | NewSeed Int
    | Deliver String
    | ExportYaml String
    | ToggleExportMenu
    | DismissError
    | ToggleEditing
    | DraftChanged Field String
    | CommitDraft Field
    | RevertDraft Field
    | ApplyEdit Edit
    | PickSchema String
    | AddFreeEnumConst String String
    | SetPrimitive Edit.Property
    | ChooseFormat String Bool (Maybe Edit.Property)
    | OpenConstraint String String String
    | ConstraintFormChanged ConstraintForm
    | SubmitConstraint
    | CancelConstraint
    | Undo
    | Redo
    | OpenPicker Relation
    | PickerText String
    | ClosePicker
    | OpenRename
    | OpenDelete
    | OpenNew
    | DialogText String
    | NewKind String
    | NewPrimitive String
    | NewQuery String
    | NewItemsAre Relation
    | NewAddChild String
    | NewRemoveChild String
    | ConfirmDialog
    | CloseDialog
    | ShowChanges Bool
    | ShowEdits Bool
    | ChooseCompare CompareChoice
    | ToggleCompared Int
    | BringIn
    | AskRevert Int
    | ConfirmRevert
    | CancelRevert
    | CopyLog (List String)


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
            case D.decodeValue (D.map2 Tuple.pair (D.field "id" D.int) (D.field "tag" D.string)) value of
                Ok ( id, tag ) ->
                    case Dict.get id model.pending of
                        Just purpose ->
                            respond purpose tag value { model | pending = Dict.remove id model.pending }

                        Nothing ->
                            ( model, Cmd.none )

                Err _ ->
                    ( model, Cmd.none )

        SourceInput place field value ->
            let
                f =
                    sourceForm place model
            in
            case gitHubLink value of
                Just (PullLink owner repo number) ->
                    -- a pasted link to a pull request opens it, or compares with it
                    setSourceForm place { f | open = Nothing } model
                        |> useSource place (Pull { owner = owner, repo = repo, number = number })

                Just (RepoLink owner repo ref) ->
                    -- a pasted link fills all three
                    setSourceForm place
                        { f
                            | owner = owner
                            , repo = repo
                            , ref = Maybe.withDefault (defaultBranchOf model.gitHub owner repo |> Maybe.withDefault f.ref) ref
                            , open = Nothing
                            , typed = False
                        }
                        model
                        |> loadRefs owner repo

                Nothing ->
                    ( setSourceForm place (setSourceField field value { f | open = Just field, typed = True, index = 0 }) model, Cmd.none )

        SourceFocus place field ->
            let
                f =
                    sourceForm place model
            in
            -- nothing is highlighted on entering, so Enter opens what the fields hold; typing or
            -- an arrow highlights a suggestion
            setSourceForm place { f | open = Just field, typed = False, index = -1 } model
                |> (case field of
                        RefField ->
                            loadRefs f.owner f.repo

                        _ ->
                            loadForks
                   )

        SourceBlur place ->
            let
                f =
                    sourceForm place model
            in
            ( setSourceForm place { f | open = Nothing } model, Cmd.none )

        SourceKey place field key ->
            let
                f =
                    sourceForm place model

                shown =
                    shownSuggestions model.gitHub f field

                n =
                    List.length shown
            in
            case key of
                "ArrowDown" ->
                    ( setSourceForm place { f | open = Just field, index = modBy (max 1 n) (f.index + 1) } model, Cmd.none )

                "ArrowUp" ->
                    ( setSourceForm place
                        { f
                            | open = Just field
                            , index =
                                if f.index <= 0 then
                                    n - 1

                                else
                                    f.index - 1
                        }
                        model
                    , Cmd.none
                    )

                "Escape" ->
                    ( setSourceForm place { f | open = Nothing } model, Cmd.none )

                "Enter" ->
                    case ( f.index >= 0, List.drop f.index shown |> List.head ) of
                        ( True, Just ( value, _ ) ) ->
                            update (SourcePick place field value) model

                        _ ->
                            update (SourceSubmit place) model

                _ ->
                    ( model, Cmd.none )

        SourcePick place field value ->
            let
                f =
                    setSourceField field value (sourceForm place model)

                -- an owner with one repository, such as a fork, fills it in, and a repository
                -- its default branch
                withRepo =
                    case ( field, sourceSuggestions model.gitHub { f | typed = False } RepoField ) of
                        ( OwnerField, [ ( repo, _ ) ] ) ->
                            { f | repo = repo }

                        _ ->
                            f

                withRef =
                    if field == RefField then
                        withRepo

                    else
                        { withRepo | ref = defaultBranchOf model.gitHub withRepo.owner withRepo.repo |> Maybe.withDefault withRepo.ref }
            in
            setSourceForm place { withRef | open = Nothing, typed = False, index = 0 } model
                |> loadRefs withRef.owner withRef.repo

        SourceSubmit place ->
            let
                f =
                    sourceForm place model

                g =
                    { owner = String.trim f.owner, repo = String.trim f.repo, ref = String.trim f.ref }
            in
            if g.owner == "" || g.repo == "" || g.ref == "" then
                case place of
                    CompareForm ->
                        editChanges (\c -> { c | compareError = Just "Fill in the owner, the repository and the ref to compare with." }) model

                    StartForm ->
                        ( { model | error = Just "Fill in the owner, the repository and the ref to open from GitHub." }, Cmd.none )

            else
                setSourceForm place { f | open = Nothing } model |> useSource place (GitHub g)

        OpenSignIn ->
            ( { model | dialog = Just (SignInDialog { token = "", progress = NotSent, andThen = Nothing }) }, Cmd.none )

        SetToken token ->
            editDialog
                (\dialog ->
                    case dialog of
                        SignInDialog d ->
                            SignInDialog { d | token = token, progress = edited d.progress }

                        _ ->
                            dialog
                )
                model

        SignIn ->
            case model.dialog of
                Just (SignInDialog d) ->
                    if String.trim d.token == "" then
                        refuse "Paste a token first." model

                    else
                        sendDialog PSignIn "SignIn" [ ( "token", E.string d.token ) ] model

                _ ->
                    ( model, Cmd.none )

        SignOut ->
            send PSignOut [ ( "tag", E.string "SignOut" ) ] (setUser Nothing model)

        OpenSave ->
            signedIn OpenSave (\m -> ( m, Task.perform SaveFormAt Time.now )) model

        SaveFormAt now ->
            onCurrent
                (\db _ ws m ->
                    ( { m
                        | dialog =
                            Just
                                (SaveDialog
                                    { db = db
                                    , onto = commitsOnto m.gitHub ws.saved /= Nothing
                                    , branch = "taxonomy-edits-" ++ stamp now
                                    , message =
                                        case Maybe.map .log ws.changes.own of
                                            Just [ only ] ->
                                                only

                                            _ ->
                                                "Update the taxonomy"
                                    , progress =
                                        -- one whose dialog was closed is still running
                                        if isPending db isSave m then
                                            Sending

                                        else
                                            NotSent
                                    }
                                )
                      }
                    , Cmd.none
                    )
                )
                model

        SetSaveOnto onto ->
            editSave (\d -> { d | onto = onto }) model

        SetSaveBranch branch ->
            editSave (\d -> { d | branch = branch }) model

        SetSaveMessage message ->
            editSave (\d -> { d | message = message }) model

        SaveToGitHub ->
            case model.dialog of
                Just (SaveDialog d) ->
                    if (not d.onto && String.trim d.branch == "") || String.trim d.message == "" then
                        refuse "The branch and the commit message cannot be empty." model

                    else if isPending d.db isSave model then
                        ( model, Cmd.none )

                    else
                        sendDialog (InTab d.db (PSave { onto = d.onto }))
                            "Save"
                            [ ( "db", E.string d.db )
                            , ( "onto", E.bool d.onto )
                            , ( "branch", E.string d.branch )
                            , ( "message", E.string d.message )
                            ]
                            model

                _ ->
                    ( model, Cmd.none )

        OpenPullDialog title ->
            signedIn (OpenPullDialog title)
                (onCurrent (\db _ _ m -> ( { m | dialog = Just (PullDialog { db = db, title = title, progress = NotSent }) }, Cmd.none )))
                model

        SetPullTitle title ->
            editDialog
                (\dialog ->
                    case dialog of
                        PullDialog d ->
                            PullDialog { d | title = title, progress = edited d.progress }

                        _ ->
                            dialog
                )
                model

        CreatePull ->
            case model.dialog of
                Just (PullDialog d) ->
                    if String.trim d.title == "" then
                        refuse "The title cannot be empty." model

                    else
                        sendDialog (InTab d.db POpenPull) "OpenPull" [ ( "db", E.string d.db ), ( "title", E.string d.title ) ] model

                _ ->
                    ( model, Cmd.none )

        RefreshPull ->
            onCurrent (\db _ _ -> refreshPull db) model

        OpenReview event ->
            signedIn (OpenReview event)
                (onCurrent (\db _ _ m -> ( { m | dialog = Just (ReviewDialog { db = db, event = event, body = "", progress = NotSent }) }, Cmd.none )))
                model

        SetReviewBody body ->
            editDialog
                (\dialog ->
                    case dialog of
                        ReviewDialog d ->
                            ReviewDialog { d | body = body, progress = edited d.progress }

                        _ ->
                            dialog
                )
                model

        SubmitReview ->
            case model.dialog of
                Just (ReviewDialog d) ->
                    if d.event == "REQUEST_CHANGES" && String.trim d.body == "" then
                        refuse "Say what should change." model

                    else
                        pullAction d.db "Review" [ ( "event", E.string d.event ), ( "body", E.string d.body ) ] model

                _ ->
                    ( model, Cmd.none )

        OpenMerge ->
            onCurrent (\db _ _ m -> ( { m | dialog = Just (MergeDialog { db = db, progress = NotSent }) }, Cmd.none )) model

        MergePull ->
            case model.dialog of
                Just (MergeDialog d) ->
                    pullAction d.db "Merge" [] model

                _ ->
                    ( model, Cmd.none )

        CloseWorkspace db ->
            case ( Dict.get db model.tabs, workspaceIn db model ) of
                ( Just tab, Just ws ) ->
                    if ws.changes.unsaved > 0 then
                        ( { model | dialog = Just (CloseWorkspaceDialog { db = db, title = tab.title, changes = ws.changes.unsaved }) }, Cmd.none )

                    else
                        closeWorkspace db model

                _ ->
                    -- still loading, or failed to: nothing to lose
                    closeWorkspace db model

        OpenAgain db ->
            case Dict.get db model.tabs of
                Just tab ->
                    openTab tab.source tab.title tab.params (bridgeSource tab.source) model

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
                (E.object [ ( "kind", E.string "text" ), ( "text", E.string text ) ])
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

        SuggestionsScrolled for s ->
            moreSuggestions for s model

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
                                    query (PListMembers name) db T.membersSql [ E.string name ]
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
                        open Set.insert |> query (PUsers name) db T.usersSql [ E.string name ]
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
                    deliver db
                        ("definition-" ++ how)
                        "Definition"
                        [ ( "schema", E.string (Maybe.withDefault "" p.selected) ), ( "deliver", E.string how ) ]
                )
                model

        Shuffle ->
            ( model, Random.generate NewSeed (Random.int 2 999999) )

        NewSeed seed ->
            setParams False (\p -> { p | seed = seed }) model

        Deliver how ->
            onCurrent
                (\db p _ m ->
                    deliver db
                        how
                        "Example"
                        [ ( "schema", E.string (Maybe.withDefault "" p.selected) )
                        , ( "seed", E.int p.seed )
                        , ( "depth", E.null )
                        , ( "deliver", E.string how )
                        ]
                        { m | status = Just "Generating the whole example…" }
                )
                model

        ExportYaml form ->
            onCurrent
                (\db _ _ m ->
                    deliver db
                        "export"
                        "Export"
                        [ ( "form", E.string form )
                        , ( "deliver", E.string "download" )
                        , ( "filename"
                          , E.string
                                (if form == "core" then
                                    "Master-OB-OpenAPI.core.yaml"

                                 else
                                    "Master-OB-OpenAPI.yaml"
                                )
                          )
                        ]
                        { m | exportMenu = False }
                )
                model

        ToggleExportMenu ->
            ( { model | exportMenu = not model.exportMenu }, Cmd.none )

        DismissError ->
            ( { model | error = Nothing }, Cmd.none )

        ToggleEditing ->
            ( { model | editing = not model.editing }, Cmd.none )
                |> andThen (editSchema (\s -> { s | picker = Nothing }))
                |> andThen
                    (if model.editing then
                        \m -> ( m, Cmd.none )

                     else
                        -- editing happens in Details, so Edit opens it, as a tab click would
                        setParams False (\p -> { p | tab = Details })
                    )

        DraftChanged field text ->
            editSchema (setDraft field { text = text, error = Nothing }) model

        CommitDraft field ->
            onCurrent
                (\db _ ws m ->
                    case ws.schema |> Maybe.andThen (\page -> Dict.get (fieldKey field) page.drafts |> Maybe.andThen (\draft -> fieldEdit page field draft.text |> Maybe.map (\( current, edit ) -> ( page.name, draft.text == current, edit )))) of
                        Just ( _, True, _ ) ->
                            ( setSchema db (dropDraft field) m, Cmd.none )

                        Just ( name, False, edit ) ->
                            applyEdit db (AfterDraft name (fieldKey field)) edit m

                        Nothing ->
                            ( m, Cmd.none )
                )
                model

        RevertDraft field ->
            editSchema (dropDraft field) model

        ApplyEdit edit ->
            onCurrent (\db _ _ -> applyEdit db AfterPlain edit) model

        PickSchema child ->
            onHeader
                (\db page header m ->
                    case page.picker of
                        Just picker ->
                            applyEdit db (AfterPicker page.name) (Edit.AddReference { parent = header.name, relation = picker.relation, child = child }) m

                        Nothing ->
                            ( m, Cmd.none )
                )
                model

        AddFreeEnumConst field jsonType ->
            onHeader
                (\db page header m ->
                    let
                        textOf f =
                            Dict.get (fieldKey f) page.drafts |> Maybe.map .text |> Maybe.withDefault ""

                        constText =
                            String.trim (textOf (FNewConst field))
                    in
                    case parseConst jsonType constText of
                        Ok const ->
                            applyEdit db
                                (AfterNewEnumConst page.name field)
                                (Edit.UpsertEnumConst header.name
                                    { field = field, const = const, title = textOf (FNewTitle field), description = textOf (FNewDescription field) }
                                )
                                m

                        Err why ->
                            ( setSchema db (setDraft (FNewConst field) { text = constText, error = Just why }) m, Cmd.none )
                )
                model

        SetPrimitive property ->
            onHeader (\db _ header -> applyEdit db AfterPlain (Edit.UpsertItemTypeProperty header.name property)) model

        ChooseFormat prop enumeration property ->
            editSchema (\s -> { s | enumerationChosen = Dict.insert prop enumeration s.enumerationChosen }) model
                |> andThen
                    (case property of
                        Just q ->
                            update (SetPrimitive q)

                        Nothing ->
                            \m -> ( m, Cmd.none )
                    )

        OpenConstraint field const prop ->
            editSchema (\s -> { s | constraintForm = Just { field = field, const = const, prop = prop, format = Nothing, pattern = "", error = Nothing } }) model

        ConstraintFormChanged form ->
            editSchema (\s -> { s | constraintForm = Just { form | error = Nothing } }) model

        CancelConstraint ->
            editSchema (\s -> { s | constraintForm = Nothing }) model

        SubmitConstraint ->
            onHeader
                (\db page header m ->
                    case page.constraintForm of
                        Just form ->
                            let
                                pattern =
                                    String.trim form.pattern
                            in
                            if form.format == Nothing && pattern == "" then
                                editSchema (\s -> { s | constraintForm = Just { form | error = Just "Enter a pattern, or choose date or date-time." } }) m

                            else
                                applyEdit db
                                    (AfterConstraint page.name)
                                    (Edit.UpsertEnumConstProp header.name
                                        form.field
                                        (constValue form.const)
                                        { prop = form.prop
                                        , format = form.format
                                        , pattern =
                                            if form.format == Nothing then
                                                Just pattern

                                            else
                                                Nothing
                                        }
                                    )
                                    m

                        Nothing ->
                            ( m, Cmd.none )
                )
                model

        Undo ->
            onCurrent (\db _ _ -> ask db (PApply AfterPlain) "Undo" []) model

        Redo ->
            onCurrent (\db _ _ -> ask db (PApply AfterPlain) "Redo" []) model

        OpenPicker relation ->
            pick { relation = relation, text = "", suggestions = [], next = Nothing, error = Nothing } model

        PickerText text ->
            case currentSchema model |> Maybe.andThen .picker of
                Just picker ->
                    pick { picker | text = text, error = Nothing } model

                Nothing ->
                    ( model, Cmd.none )

        ClosePicker ->
            editSchema (\s -> { s | picker = Nothing }) model

        OpenRename ->
            onHeader
                (\db _ h ->
                    askUsers db h.name (RenameDialog { db = db, name = h.name, kind = h.kind, text = h.name, users = Nothing, error = Nothing })
                )
                model

        OpenDelete ->
            onHeader (\db _ h -> askUsers db h.name (DeleteDialog { db = db, name = h.name, users = Nothing, error = Nothing })) model

        OpenNew ->
            onCurrent
                (\db _ _ m ->
                    newSuggestions { m | dialog = Just (NewDialog (newSchema db "" "element")) }
                )
                model

        DialogText text ->
            editDialog
                (\dialog ->
                    case dialog of
                        RenameDialog d ->
                            RenameDialog { d | text = text, error = Nothing }

                        NewDialog d ->
                            NewDialog { d | name = text, error = Nothing }

                        _ ->
                            dialog
                )
                model

        NewKind kind ->
            setNew (\d -> newSchema d.db d.name kind) model |> newSuggestions

        NewItemsAre relation ->
            ( setNew (\d -> { d | itemsAre = relation }) model, Cmd.none )

        NewPrimitive prop ->
            ( setNew (\d -> { d | primitive = Just prop, error = Nothing }) model, Cmd.none )

        NewQuery text ->
            setNew (\d -> { d | query = text }) model |> newSuggestions

        NewAddChild name ->
            ( setNew
                (\d ->
                    { d
                        | children =
                            -- a second click on a chosen one takes it out
                            if List.member name d.children then
                                List.filter ((/=) name) d.children

                            else
                                d.children ++ [ name ]
                        , error = Nothing
                    }
                )
                model
            , Cmd.none
            )

        NewRemoveChild name ->
            ( setNew (\d -> { d | children = List.filter ((/=) name) d.children }) model, Cmd.none )

        ConfirmDialog ->
            case model.dialog of
                Just (RenameDialog d) ->
                    if d.text == d.name then
                        ( { model | dialog = Nothing }, Cmd.none )

                    else
                        applyEdit d.db (AfterRename (String.trim d.text)) (Edit.RenameSchema d.name (String.trim d.text)) model

                Just (DeleteDialog d) ->
                    applyEdit d.db AfterDelete (Edit.DeleteSchema d.name) model

                Just (CloseWorkspaceDialog d) ->
                    closeWorkspace d.db { model | dialog = Nothing }

                Just (NewDialog d) ->
                    let
                        references =
                            case newRelation d of
                                Just relation ->
                                    List.map (\c -> ( relation, c )) d.children

                                Nothing ->
                                    []

                        name =
                            String.trim d.name

                        create =
                            Edit.CreateSchema { name = name, kind = d.kind, references = references }
                    in
                    applyEdit d.db
                        (AfterCreate name)
                        (case firstPrimitive d of
                            Just prop ->
                                Edit.Compound [ create, Edit.UpsertItemTypeProperty name (toProperty (usualPrimitive prop)) ]

                            Nothing ->
                                create
                        )
                        model

                _ ->
                    -- the GitHub dialogs send with messages of their own
                    ( model, Cmd.none )

        CloseDialog ->
            ( { model | dialog = Nothing }, Cmd.none )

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
                                        List.filter (\j -> not (List.member j (withDependencies changes.dependencies i))) c.unticked

                                    else
                                        -- unticking it unticks the edits that need it
                                        Set.toList (Set.fromList (c.unticked ++ withDependents changes.dependencies i))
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
                                "BringIn"
                                [ ( "otherDb", E.string (Route.dbName c.with) )
                                , ( "source", bridgeSource c.with )
                                , ( "dropped", E.list E.int ws.changes.unticked )
                                , ( "expected", E.int (List.length c.changes.edits) )
                                ]
                                m

                        Nothing ->
                            ( m, Cmd.none )
                )
                model

        AskRevert i ->
            editChanges
                (\c ->
                    { c
                        | confirmRevert = Maybe.map (\own -> withDependents own.dependencies i) c.own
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
                                "Revert"
                                [ ( "indexes", E.list E.int indexes ), ( "expected", E.int (List.length own.edits) ) ]
                                m

                        _ ->
                            ( m, Cmd.none )
                )
                model

        CopyLog log ->
            send (PDeliver "log") [ ( "tag", E.string "Copy" ), ( "text", E.string (changeLogMarkdown log) ) ] model


{-| What a source form names, opened or compared with. One that is open already is shown where
it was left. -}
useSource : FormPlace -> Source -> Model -> ( Model, Cmd Msg )
useSource place source model =
    case place of
        StartForm ->
            ( { model | error = Nothing }, Nav.pushUrl model.key (tabUrl model source) )

        CompareForm ->
            compareWith (Just source) model


compareWith : Maybe Source -> Model -> ( Model, Cmd Msg )
compareWith other model =
    editChanges (\c -> { c | compareOther = False, compareError = Nothing }) model
        |> andThen (setParams True (\p -> { p | compare = other }))


{-| Sends the dialog's form to GitHub, once: not again while an answer is on its way -}
sendDialog : Purpose -> String -> List ( String, E.Value ) -> Model -> ( Model, Cmd Msg )
sendDialog purpose tag fields model =
    if List.member purpose (Dict.values model.pending) then
        ( model, Cmd.none )

    else
        send purpose (( "tag", E.string tag ) :: fields) { model | dialog = Maybe.map (setProgress Sending) model.dialog }


isSave : TabPurpose -> Bool
isSave p =
    case p of
        PSave _ ->
            True

        _ ->
            False


{-| A review or a merge of a tab's pull request -}
pullAction : String -> String -> List ( String, E.Value ) -> Model -> ( Model, Cmd Msg )
pullAction db tag fields model =
    case workspaceIn db model |> Maybe.andThen (.saved >> .pull) of
        Just pr ->
            sendDialog (InTab db PPullAction) tag (( "db", E.string db ) :: ( "repo", E.string pr.repo ) :: ( "number", E.int pr.number ) :: fields) model

        Nothing ->
            ( model, Cmd.none )


deliver : String -> String -> String -> List ( String, E.Value ) -> Model -> ( Model, Cmd Msg )
deliver db what tag fields =
    send (PDeliver what) (( "tag", E.string tag ) :: ( "db", E.string db ) :: fields)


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


setDraft : Field -> Draft -> SchemaPage -> SchemaPage
setDraft field draft page =
    { page | drafts = Dict.insert (fieldKey field) draft page.drafts }


dropDraft : Field -> SchemaPage -> SchemaPage
dropDraft field page =
    { page | drafts = Dict.remove (fieldKey field) page.drafts }


{-| Opens or changes the picker, and asks for what it suggests -}
pick : Picker -> Model -> ( Model, Cmd Msg )
pick picker =
    onHeader
        (\db _ header model ->
            setSchema db (\s -> { s | picker = Just picker }) model
                |> suggest ForPicker db header.kind picker.relation header.name picker.text
        )


{-| Opens a dialog that says which schemas use one -}
askUsers : String -> String -> Dialog -> Model -> ( Model, Cmd Msg )
askUsers db name dialog model =
    query PDialogUsers db T.usersSql [ E.string name ] { model | dialog = Just dialog }


newSchema : String -> String -> String -> NewSchema
newSchema db name kind =
    { db = db, kind = kind, name = name, children = [], query = "", suggestions = [], next = Nothing, itemsAre = AllOf, primitive = Nothing, error = Nothing }


newSuggestions : Model -> ( Model, Cmd Msg )
newSuggestions model =
    case model.dialog of
        Just (NewDialog d) ->
            case newRelation d of
                Just relation ->
                    suggest ForNew d.db d.kind relation "" d.query model

                Nothing ->
                    ( model, Cmd.none )

        _ ->
            ( model, Cmd.none )


{-| A free-entry enumeration constant's const, typed as its primitive is -}
parseConst : String -> String -> Result String E.Value
parseConst jsonType text =
    if text == "" then
        Err "Enter a value."

    else
        case jsonType of
            "number" ->
                String.toFloat text |> Maybe.map E.float |> Result.fromMaybe "Enter a number."

            "integer" ->
                String.toInt text |> Maybe.map E.int |> Result.fromMaybe "Enter a whole number."

            "boolean" ->
                case text of
                    "true" ->
                        Ok (E.bool True)

                    "false" ->
                        Ok (E.bool False)

                    _ ->
                        Err "Enter true or false."

            _ ->
                Ok (E.string text)


constValue : String -> E.Value
constValue c =
    D.decodeString D.value c |> Result.withDefault (E.string c)


{-| The value a field shows when no draft is open, and the edit that sets it to the text -}
fieldEdit : SchemaPage -> Field -> String -> Maybe ( String, Edit )
fieldEdit page field text =
    let
        ownEnumConst name f c =
            page.enumConsts |> List.filter (\o -> o.source == name && o.field == f && o.const == c) |> List.head
    in
    headerOf page
        |> Maybe.andThen
            (\h ->
                case field of
                    FDescription ->
                        Just ( h.description, Edit.SetDescription h.name text )

                    FUsageTips ->
                        Just ( h.usageTips, Edit.SetUsageTips h.name text )

                    FEnumConstTitle f c ->
                        ownEnumConst h.name f c
                            |> Maybe.map (\o -> ( o.title, Edit.UpsertEnumConst h.name { field = f, const = constValue c, title = text, description = o.description } ))

                    FEnumConstDescription f c ->
                        ownEnumConst h.name f c
                            |> Maybe.map (\o -> ( o.description, Edit.UpsertEnumConst h.name { field = f, const = constValue c, title = o.title, description = text } ))

                    FPattern prop ->
                        ownPrimitive page h.name prop
                            |> Maybe.map
                                (\p ->
                                    let
                                        pattern =
                                            String.trim text
                                    in
                                    ( Maybe.withDefault "" p.pattern
                                    , Edit.UpsertItemTypeProperty h.name
                                        (toProperty
                                            (if pattern == "" then
                                                { p | pattern = Nothing }

                                             else
                                                { p | pattern = Just pattern, format = Nothing }
                                            )
                                        )
                                    )
                                )

                    _ ->
                        Nothing
            )


ownPrimitive : SchemaPage -> String -> String -> Maybe T.Primitive
ownPrimitive page name prop =
    page.primitives |> List.filter (\p -> p.source == name && p.prop == prop) |> List.head


toProperty : T.Primitive -> Edit.Property
toProperty p =
    { prop = p.prop, jsonType = p.jsonType, isArray = p.isArray, format = p.format, pattern = p.pattern, uniqueItems = p.uniqueItems, required = p.required }


fieldValue : SchemaPage -> Field -> String
fieldValue page field =
    case Dict.get (fieldKey field) page.drafts of
        Just d ->
            d.text

        Nothing ->
            fieldEdit page field "" |> Maybe.map Tuple.first |> Maybe.withDefault ""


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


capitalize : String -> String
capitalize s =
    String.toUpper (String.left 1 s) ++ String.dropLeft 1 s


{-| Where a rejected edit's reason shows: under its field, in its dialog or picker, or at
the top, as when the schema it was made on is no longer shown. Nothing was applied, so there
is nothing to undo. -}
rejected : String -> After -> String -> Model -> Model
rejected db after err model =
    let
        atTop =
            { model | error = Just err }

        onPage name f =
            if (workspaceIn db model |> Maybe.andThen .schema |> Maybe.map .name) == Just name then
                setSchema db f model

            else
                { model | error = Just (name ++ " was not changed: " ++ err) }

        inDialog =
            if Maybe.andThen dialogDb model.dialog == Just db then
                { model
                    | dialog =
                        Maybe.map
                            (\dialog ->
                                case dialog of
                                    RenameDialog d ->
                                        RenameDialog { d | error = Just err }

                                    DeleteDialog d ->
                                        DeleteDialog { d | error = Just err }

                                    NewDialog d ->
                                        NewDialog { d | error = Just err }

                                    _ ->
                                        dialog
                            )
                            model.dialog
                }

            else
                atTop
    in
    case after of
        AfterDraft name key ->
            onPage name (\s -> { s | drafts = Dict.update key (Maybe.map (\d -> { d | error = Just err })) s.drafts })

        AfterNewEnumConst name field ->
            onPage name
                (\s ->
                    { s
                        | drafts =
                            Dict.update (fieldKey (FNewConst field))
                                (\d -> Just { text = Maybe.withDefault "" (Maybe.map .text d), error = Just err })
                                s.drafts
                    }
                )

        AfterPicker name ->
            onPage name (\s -> { s | picker = Maybe.map (\p -> { p | error = Just err }) s.picker })

        AfterConstraint name ->
            onPage name (\s -> { s | constraintForm = Maybe.map (\f -> { f | error = Just err }) s.constraintForm })

        AfterRevert ->
            setChanges db (\c -> { c | error = Just err }) model

        AfterBringIn ->
            setChanges db (\c -> { c | compareError = Just err }) model

        AfterPlain ->
            atTop

        AfterRename _ ->
            inDialog

        AfterDelete ->
            inDialog

        AfterCreate _ ->
            inDialog


{-| An edit went in: the tab it was made in shows it, and its markers and counts follow -}
applied : String -> After -> D.Value -> Model -> ( Model, Cmd Msg )
applied db after value model =
    let
        updated =
            setWorkspace db (recheck value) model

        onPage name f =
            refresh db
                (setSchema db
                    (\s ->
                        if s.name == name then
                            f s

                        else
                            s
                    )
                    updated
                )

        go push change =
            refreshList db (closeDialogOf db updated) |> andThen (setParamsOf db push change)
    in
    (case after of
        AfterDraft name key ->
            onPage name
                (\s ->
                    case Dict.get key s.drafts of
                        Just d ->
                            { s | settling = ( key, d.text ) :: s.settling }

                        Nothing ->
                            s
                )

        AfterNewEnumConst name field ->
            onPage name (\s -> List.foldl dropDraft s [ FNewConst field, FNewTitle field, FNewDescription field ])

        AfterPicker name ->
            onPage name (\s -> { s | picker = Nothing })

        AfterConstraint name ->
            onPage name (\s -> { s | constraintForm = Nothing })

        AfterRename name ->
            go False (\p -> { p | selected = Just name })

        AfterDelete ->
            go False (\p -> { p | selected = Nothing })

        AfterCreate name ->
            go True (\p -> { p | selected = Just name, tab = Details })

        AfterPlain ->
            refresh db updated

        AfterRevert ->
            refresh db (setChanges db (\c -> { c | confirmRevert = Nothing }) updated)

        AfterBringIn ->
            refresh db (setChanges db (\c -> { c | unticked = [], compareError = Nothing }) updated)
    )
        -- the markers and the changed filter follow the changes, and a comparison follows both
        |> andThen (requestChanges db)
        |> andThen (requestCompare db)


{-| The workspace's problems and history, as an answer that changed it says they are now -}
recheck : D.Value -> Workspace -> Workspace
recheck value ws =
    { ws
        | problems = D.decodeValue (D.field "problems" (D.list T.problemDecoder)) value |> Result.withDefault [] |> problemsByName
        , history =
            D.decodeValue (D.field "history" (D.map2 (\u r -> { undo = u, redo = r }) (D.field "undo" D.int) (D.field "redo" D.int))) value
                |> Result.withDefault { undo = 0, redo = 0 }
    }


changesDecoder : D.Decoder Changes
changesDecoder =
    D.map3 Changes
        (D.field "edits" (D.list D.value))
        (D.field "dependencies" (D.list (D.list D.int)))
        (D.field "log" (D.list D.string))


respond : Purpose -> String -> D.Value -> Model -> ( Model, Cmd Msg )
respond purpose tag value model =
    let
        err =
            D.decodeValue (D.field "error" D.string) value |> Result.withDefault "The request failed"
    in
    if tag == "Nothing" then
        ( model, Cmd.none )

    else
        case ( purpose, tag == "Failed" ) of
            ( InTab db p, True ) ->
                ( failedInTab db p err model |> settle db, Cmd.none )

            ( InTab db p, False ) ->
                answeredInTab db p value model |> Tuple.mapFirst (settle db)

            ( _, True ) ->
                ( failed purpose err model, Cmd.none )

            ( _, False ) ->
                answered purpose value model


failed : Purpose -> String -> Model -> Model
failed purpose err model =
    let
        gitHub =
            model.gitHub
    in
    case purpose of
        PForks ->
            -- suggestions are a help: without them the fields still take any text
            { model | gitHub = { gitHub | forks = Just [] } }

        PRefs key ->
            { model | gitHub = { gitHub | refs = Dict.insert key { branches = [], tags = [] } gitHub.refs } }

        PPulls ->
            { model | gitHub = { gitHub | pulls = Just (Err err) } }

        PSignIn ->
            case model.dialog of
                Just (SignInDialog _) ->
                    { model | dialog = Maybe.map (setProgress (Refused err)) model.dialog }

                _ ->
                    { model | error = Just err }

        _ ->
            { model | status = Nothing, error = Just err }


{-| A request about a tab failed: the reason shows where what was asked for would -}
failedInTab : String -> TabPurpose -> String -> Model -> Model
failedInTab db purpose err model =
    let
        -- in the dialog that sent it, if it is still open
        inDialog isIt why =
            case model.dialog of
                Just dialog ->
                    if dialogDb dialog == Just db && isIt dialog then
                        { model | dialog = Just (setProgress (Refused err) dialog) }

                    else
                        { model | error = Just why }

                Nothing ->
                    { model | error = Just why }
    in
    case purpose of
        POpen ->
            setTab db (\tab -> { tab | file = CouldNotOpen err }) model

        PListPage ->
            setList db
                (\l ->
                    if l.state == Replacing then
                        -- a failed search shows no rows from the one before
                        { l | rows = [], count = Nothing, state = ListFailed err }

                    else
                        { l | state = ListFailed err }
                )
                model

        PListRefresh ->
            setList db (\l -> { l | state = ListFailed err }) model

        PListCount ->
            -- the page's query, which has the same condition, fails too and says why
            model

        PExample ->
            setSchema db
                (\s ->
                    let
                        example =
                            s.example
                    in
                    { s | example = { example | error = Just err } }
                )
                model

        PDefinition ->
            setSchema db
                (\s ->
                    let
                        definition =
                            s.definition
                    in
                    { s | definition = { definition | error = Just err } }
                )
                model

        PApply after ->
            rejected db after (capitalize err) model

        PChanges ->
            setChanges db (\c -> { c | error = Just err }) model

        PCompare _ ->
            setChanges db (\c -> { c | compareError = Just err }) model

        PSave _ ->
            inDialog
                (\d ->
                    case d of
                        SaveDialog _ ->
                            True

                        _ ->
                            False
                )
                ("Could not save to GitHub: " ++ err)

        POpenPull ->
            inDialog
                (\d ->
                    case d of
                        PullDialog _ ->
                            True

                        _ ->
                            False
                )
                ("Could not open the pull request: " ++ err)

        PPullAction ->
            inDialog
                (\d ->
                    case d of
                        ReviewDialog _ ->
                            True

                        MergeDialog _ ->
                            True

                        _ ->
                            False
                )
                err

        _ ->
            { model | status = Nothing, error = Just err }


answered : Purpose -> D.Value -> Model -> ( Model, Cmd Msg )
answered purpose value model =
    let
        gitHub =
            model.gitHub
    in
    case purpose of
        PForks ->
            ( { model
                | gitHub =
                    { gitHub
                        | forks =
                            D.decodeValue
                                (D.field "forks"
                                    (D.list
                                        (D.map3 Fork (D.field "owner" D.string) (D.field "repo" D.string) (D.field "defaultBranch" D.string))
                                    )
                                )
                                value
                                |> Result.withDefault []
                                |> Just
                    }
              }
            , Cmd.none
            )

        PRefs key ->
            ( { model
                | gitHub =
                    { gitHub
                        | refs =
                            Dict.insert key
                                (D.decodeValue
                                    (D.map2 (\b t -> { branches = b, tags = t })
                                        (D.field "branches" (D.list D.string))
                                        (D.field "tags" (D.list D.string))
                                    )
                                    value
                                    |> Result.withDefault { branches = [], tags = [] }
                                )
                                gitHub.refs
                    }
              }
            , Cmd.none
            )

        PPulls ->
            ( { model
                | gitHub =
                    { gitHub
                        | pulls =
                            Just
                                (D.decodeValue
                                    (D.field "pulls"
                                        (D.list
                                            (D.map5 PullSummary
                                                (D.field "number" D.int)
                                                (D.field "title" D.string)
                                                (D.field "author" D.string)
                                                (D.field "head" D.string)
                                                (D.field "draft" D.bool)
                                            )
                                        )
                                    )
                                    value
                                    |> Result.mapError D.errorToString
                                )
                    }
              }
            , Cmd.none
            )

        PSignIn ->
            let
                user =
                    D.decodeValue (D.map2 (\l n -> { login = l, name = n }) (D.field "login" D.string) (D.field "name" D.string)) value
                        |> Result.toMaybe

                ( dialog, next ) =
                    case model.dialog of
                        Just (SignInDialog d) ->
                            ( Nothing, d.andThen )

                        other ->
                            ( other, Nothing )
            in
            -- the pull requests' bars learn whether one can merge
            Dict.keys model.tabs
                |> List.foldl (\db -> andThen (refreshPull db)) ( setUser user { model | dialog = dialog }, Cmd.none )
                |> andThen
                    (\m ->
                        case next of
                            Just msg ->
                                update msg m

                            Nothing ->
                                ( m, Cmd.none )
                    )

        PDeliver how ->
            ( { model
                | status =
                    Just
                        (case how of
                            "definition-copy" ->
                                "Copied the definition."

                            "definition-download" ->
                                "Downloaded the definition."

                            "copy" ->
                                "Copied the whole example."

                            "download" ->
                                "Downloaded the whole example."

                            "log" ->
                                "Copied the change log."

                            _ ->
                                "Exported the taxonomy."
                        )
              }
            , Cmd.none
            )

        PSignOut ->
            ( model, Cmd.none )

        PClose ->
            ( model, Cmd.none )

        InTab _ _ ->
            -- answeredInTab's
            ( model, Cmd.none )


setUser : Maybe { login : String, name : String } -> Model -> Model
setUser user model =
    let
        gitHub =
            model.gitHub
    in
    { model | gitHub = { gitHub | user = user } }


openedWorkspace : String -> D.Value -> Workspace
openedWorkspace taxonomyRepo value =
    let
        field name decoder =
            D.decodeValue (D.field name decoder) value |> Result.toMaybe
    in
    { saved =
        { origin = Maybe.map2 (\c p -> { commit = c, path = p }) (field "commit" D.string) (field "path" D.string)
        , branch = field "branch" (D.map2 (\r b -> { repo = r, branch = b }) (D.field "repo" D.string) (D.field "branch" D.string))
        , pull = field "pull" pullInfoDecoder
        , baseUnreadable = field "baseUnreadable" D.bool |> Maybe.withDefault False
        }
    , history = { undo = 0, redo = 0 }
    , problems = field "problems" (D.list T.problemDecoder) |> Maybe.withDefault [] |> problemsByName
    , overview = Nothing
    , list = emptyList
    , schema = Nothing
    , changes = emptyChanges taxonomyRepo
    }


{-| The answer to a request about a tab goes to that tab -}
answeredInTab : String -> TabPurpose -> D.Value -> Model -> ( Model, Cmd Msg )
answeredInTab db purpose value model =
    let
        only m =
            ( m, Cmd.none )
    in
    case purpose of
        POpen ->
            setTab db (\tab -> { tab | file = Open (openedWorkspace model.gitHub.taxonomyRepo value) }) model
                |> load db Nothing

        PListCount ->
            only (setList db (\l -> { l | count = rowsOf (D.field "n" D.int) value |> List.head }) model)

        PListPage ->
            let
                page =
                    rowsOf T.listRowDecoder value

                replacing =
                    (workspaceIn db model |> Maybe.map (.list >> .state)) == Just Replacing
            in
            ( setList db
                (\l ->
                    { l
                        | rows =
                            if replacing then
                                page

                            else
                                l.rows ++ page
                        , state = Ready
                    }
                )
                model
            , if replacing && model.page == OnTab db then
                Task.attempt (\_ -> Ignored) (Dom.setViewportOf "schema-list" 0 0)

              else
                Cmd.none
            )

        PListRefresh ->
            only (setList db (\l -> { l | rows = rowsOf T.listRowDecoder value, state = Ready }) model)

        PListMembers name ->
            only (setList db (\l -> { l | members = Dict.insert name (rowsOf T.listRowDecoder value) l.members }) model)

        POverview ->
            let
                rows =
                    rowsOf
                        (D.map3 (\n k d -> ( n, k, d ))
                            (D.field "name" D.string)
                            (D.field "kind" D.string)
                            (D.field "deprecated" (D.oneOf [ D.int, D.map (\b -> if b then 1 else 0) D.bool ]))
                        )
                        value
            in
            only
                (setWorkspace db
                    (\ws ->
                        { ws
                            | overview =
                                Just
                                    { kinds = Dict.fromList (List.map (\( n, k, _ ) -> ( n, k )) rows)
                                    , deprecated = List.length (List.filter (\( _, _, d ) -> d /= 0) rows)
                                    }
                        }
                    )
                    model
                )

        PHeader ->
            only
                (setSchema db
                    (\s -> { s | header = rowsOf T.headerDecoder value |> List.head |> Maybe.map Found |> Maybe.withDefault NoSuchSchema })
                    model
                )

        PReferences ->
            only (setSchema db (\s -> { s | references = rowsOf T.referenceDecoder value }) model)

        PPrimitives ->
            only (setSchema db (\s -> { s | primitives = rowsOf T.primitiveDecoder value }) model)

        PEnumConsts ->
            only (setSchema db (\s -> { s | enumConsts = rowsOf T.enumConstDecoder value }) model)

        PUsers name ->
            only
                (setSchema db
                    (\s ->
                        let
                            usedBy =
                                s.usedBy
                        in
                        { s | usedBy = { usedBy | users = Dict.insert name (rowsOf T.userDecoder value) usedBy.users } }
                    )
                    model
                )

        PExample ->
            let
                path =
                    D.list (D.oneOf [ D.string, D.map String.fromInt D.int ])

                collapsed =
                    D.decodeValue (D.field "collapsed" (D.list (D.map2 Tuple.pair (D.field "path" path) (D.field "schema" D.string)))) value
                        |> Result.withDefault []
            in
            only
                (setSchema db
                    (\s ->
                        let
                            example =
                                s.example
                        in
                        { s
                            | example =
                                { example
                                    | value = D.decodeValue (D.field "value" T.jsonDecoder) value |> Result.toMaybe
                                    , collapsed = Dict.fromList collapsed
                                }
                        }
                    )
                    model
                )

        PDefinition ->
            let
                lineLink =
                    D.oneOf
                        [ D.map DrillIn (D.field "in" D.string)
                        , D.map GoTo (D.field "ref" D.string)
                        ]

                codeAndComment =
                    D.map3 DefinitionLine (D.index 0 D.string) (D.index 1 D.string) (D.index 2 (D.nullable lineLink))
            in
            only
                (setSchema db
                    (\s ->
                        let
                            definition =
                                s.definition
                        in
                        { s
                            | definition =
                                { definition
                                    | lines = D.decodeValue (D.field "lines" (D.list codeAndComment)) value |> Result.withDefault []
                                    , unfolded = Set.empty
                                }
                        }
                    )
                    model
                )

        PApply after ->
            applied db after value model

        PChanges ->
            let
                own =
                    D.decodeValue changesDecoder value |> Result.withDefault { edits = [], dependencies = [], log = [] }

                filtersChanged =
                    Dict.get db model.tabs
                        |> Maybe.map (.params >> .q >> Search.parse >> List.member Search.Changed)
                        |> Maybe.withDefault False
            in
            setChanges db
                (\c ->
                    { c
                        | own = Just own
                        , changed = D.decodeValue (D.field "changed" (D.list D.string)) value |> Result.withDefault []
                        , unsaved = D.decodeValue (D.field "unsaved" D.int) value |> Result.withDefault (List.length own.edits)
                        , error = Nothing
                    }
                )
                model
                |> (if filtersChanged then
                        refreshList db

                    else
                        only
                   )

        PCompare other ->
            let
                changes =
                    D.decodeValue changesDecoder value |> Result.withDefault { edits = [], dependencies = [], log = [] }

                same c =
                    c.with == other && List.map (E.encode 0) c.changes.edits == List.map (E.encode 0) changes.edits
            in
            only
                (setChanges db
                    (\c ->
                        { c
                            | compared = Just { with = other, changes = changes }
                            , compareError = Nothing

                            -- what is unticked keeps only while the list stays the same
                            , unticked =
                                if Maybe.map same c.compared == Just True then
                                    c.unticked

                                else
                                    []
                        }
                    )
                    model
                )

        PSuggest for ->
            only (suggestionsArrived db for False value model)

        PSuggestMore for ->
            only (suggestionsArrived db for True value model)

        PDialogUsers ->
            let
                users =
                    Just (rowsOf T.userDecoder value)
            in
            editDialog
                (\dialog ->
                    case dialog of
                        RenameDialog d ->
                            RenameDialog { d | users = users }

                        DeleteDialog d ->
                            DeleteDialog { d | users = users }

                        _ ->
                            dialog
                )
                model

        PSave { onto } ->
            case
                ( D.decodeValue
                    (D.map5 (\r b sha u theirs -> { repo = r, branch = b, sha = sha, url = u, theirs = theirs })
                        (D.field "repo" D.string)
                        (D.field "branch" D.string)
                        (D.field "sha" D.string)
                        (D.field "url" D.string)
                        (D.field "theirs" D.int)
                    )
                    value
                , Dict.get db model.tabs
                )
            of
                ( Ok saved, Just tab ) ->
                    let
                        -- the workspace is now the branch it was saved on; a pull request's
                        -- stays its pull request when the commit went onto its branch
                        source =
                            case ( tab.source, onto, String.split "/" saved.repo ) of
                                ( Pull _, True, _ ) ->
                                    tab.source

                                ( _, _, [ owner, repo ] ) ->
                                    GitHub { owner = owner, repo = repo, ref = saved.branch }

                                _ ->
                                    tab.source

                        said =
                            case model.dialog of
                                Just (SaveDialog d) ->
                                    if d.db == db then
                                        { model | dialog = Just (SavedDialog { db = db, repo = saved.repo, branch = saved.branch, url = saved.url, message = d.message, theirs = saved.theirs }) }

                                    else
                                        model

                                _ ->
                                    -- its dialog was closed while it ran
                                    { model | status = Just ("Saved to " ++ saved.branch ++ " in " ++ saved.repo ++ ".") }
                    in
                    said
                        |> setWorkspace db (recheck value)
                        |> setChanges db (\c -> { c | unsaved = 0 })
                        |> setSaved db
                            (\s ->
                                { s
                                    | origin = Just { commit = saved.sha, path = "Master-OB-OpenAPI.yaml" }
                                    , branch = Just { repo = saved.repo, branch = saved.branch }
                                    , pull =
                                        if onto then
                                            s.pull

                                        else
                                            Nothing
                                    , baseUnreadable = s.baseUnreadable && onto
                                }
                            )
                        |> moveWorkspace db source

                _ ->
                    only model

        POpenPull ->
            case D.decodeValue pullInfoDecoder value of
                Ok pr ->
                    let
                        moved =
                            closeDialogOf db model |> setSaved db (\s -> { s | pull = Just pr })
                    in
                    case String.split "/" pr.repo of
                        [ owner, repo ] ->
                            moveWorkspace db (Pull { owner = owner, repo = repo, number = pr.number }) moved

                        _ ->
                            only moved

                Err _ ->
                    only model

        PPull ->
            case D.decodeValue pullInfoDecoder value of
                Ok pr ->
                    only (setSaved db (\s -> { s | pull = Just pr }) model)

                Err _ ->
                    only model

        PPullAction ->
            case D.decodeValue pullInfoDecoder value of
                Ok pr ->
                    only (closeDialogOf db model |> setSaved db (\s -> { s | pull = Just pr }))

                Err _ ->
                    only model

        PRename ->
            -- only now does the bridge know the new name; a save may have brought in what the
            -- default branch had, so everything on screen is asked for again
            refresh db model |> andThen (requestChanges db)


problemsByName : List T.Problem -> Dict String (List T.Problem)
problemsByName problems =
    List.foldr (\p -> Dict.update p.name (\v -> Just (p :: Maybe.withDefault [] v))) Dict.empty problems


changeLogMarkdown : List String -> String
changeLogMarkdown log =
    String.join "\n" (List.map (\sentence -> "- " ++ sentence) log)


searchLabel : String -> String
searchLabel q =
    if q == "" then
        "All schemas"

    else
        q


rowsOf : D.Decoder a -> D.Value -> List a
rowsOf decoder value =
    D.decodeValue (D.field "rows" (D.list decoder)) value |> Result.withDefault []


-- VIEW


-- Palette
--
-- Every colour the view uses, by name: a few greys from ink to white, one blue for links,
-- and a colour for each meaning (orange the current tab and changes, amber warnings, red
-- problems and removal). scripts/check_scales.mjs refuses a colour written anywhere else
-- (design doc, Visual design).


{-| Text -}
ink : Color
ink =
    rgb255 31 35 40


{-| Text of quieter controls: tabs, the file tabs -}
inkSoft : Color
inkSoft =
    rgb255 60 64 67


{-| Secondary text: labels, counts, kinds -}
grey : Color
grey =
    rgb255 110 113 118


{-| What is there but not to be read first: disabled controls, dashes, separators -}
faint : Color
faint =
    rgb255 163 166 171


{-| Borders that must show: code, a field under the pointer, bars -}
lineStrong : Color
lineStrong =
    rgb255 208 212 217


{-| Rules under headers, borders of buttons and fields -}
line : Color
line =
    rgb255 225 228 232


{-| Rules between rows; the ground of pills and of a button under the pointer -}
hairline : Color
hairline =
    rgb255 241 242 244


{-| The ground of a row under the pointer, and of code -}
wash : Color
wash =
    rgb255 248 249 250


white : Color
white =
    rgb255 255 255 255


clear : Color
clear =
    rgba255 0 0 0 0


{-| Behind a dialog -}
scrim : Color
scrim =
    rgba 0 0 0 0.3


shadow : Color
shadow =
    rgba 0 0 0 0.15


linkBlue : Color
linkBlue =
    rgb255 21 101 192


linkHover : Color
linkHover =
    rgb255 13 71 161


{-| The current tab, and what has changed -}
orange : Color
orange =
    rgb255 222 110 20


orangeTint : Color
orangeTint =
    rgb255 253 236 220


{-| Warnings: the one colour they have -}
amber : Color
amber =
    rgb255 150 110 20


{-| Problems, and what removes -}
red : Color
red =
    rgb255 180 30 30


redTint : Color
redTint =
    rgb255 253 230 230


{-| A pull request's state, as GitHub colours it -}
openGreen : Color
openGreen =
    rgb255 26 127 55


mergedPurple : Color
mergedPurple =
    rgb255 130 80 223


-- Syntax colours, shared by the JSON and YAML views


schemaKeyColor : Color
schemaKeyColor =
    rgb255 21 101 192


primitiveKeyColor : Color
primitiveKeyColor =
    rgb255 120 60 0


keywordColor : Color
keywordColor =
    rgb255 17 99 41


stringColor : Color
stringColor =
    rgb255 10 48 105


literalColor : Color
literalColor =
    rgb255 123 31 162


commentColor : Color
commentColor =
    rgb255 110 119 129


-- End of the palette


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


{-| The space left below what comes before, in a column, however tall the content: a code box
in it grows down to the bottom of the window at most, then scrolls inside itself -}
restOfHeight : List (Attribute msg)
restOfHeight =
    [ height fill, htmlAttribute (Html.Attributes.style "flex-basis" "0"), minHeightZero ]


view : Model -> Browser.Document Msg
view model =
    { title =
        case currentTab model of
            Just ( _, tab ) ->
                (case tab.file of
                    Open _ ->
                        tab.params.selected |> Maybe.map (\s -> s ++ " · ") |> Maybe.withDefault ""

                    _ ->
                        ""
                )
                    ++ tab.title

            Nothing ->
                "Orange Button Taxonomy Editor"
    , body =
        [ -- no focus style of elm-ui's, which shows on a click too: index.html rings keyboard focus only
          layoutWith { options = [ focusStyle { borderColor = Nothing, backgroundColor = Nothing, shadow = Nothing } ] } [ height fill, Font.size 14, Font.family [ Font.typeface "system-ui", Font.sansSerif ], inFront (dialogView model) ]
            (column [ width fill, height fill, minHeightZero ]
                [ topBar model
                , notices model
                , case currentTab model of
                    Just ( db, tab ) ->
                        case tab.file of
                            Open ws ->
                                workspaceView model tab ws

                            CouldNotOpen why ->
                                failedView db tab why

                            Loading ->
                                el [ padding 24, Font.color grey ] (text ("Importing " ++ tab.title ++ "…"))

                    Nothing ->
                        el [ width fill, height fill, minHeightZero, scrollbarY ] (home model)
                , workspaceTabs model
                ]
            )
        ]
    }


button : List (Attribute Msg) -> Msg -> String -> Element Msg
button attrs msg label =
    Input.button
        ([ paddingXY 12 6, Border.rounded 4, Border.width 1, Border.color line, mouseOver [ Background.color hairline ] ] ++ attrs)
        { onPress = Just msg, label = text label }


{-| The × that takes a pill or chip away: grey, darkening on hover, as every × is (an
element's item types, a workspace tab). The mark says remove; it needs no colour to. -}
closeMark : String -> Msg -> Element Msg
closeMark label msg =
    Input.button [ Font.color grey, mouseOver [ Font.color ink ], htmlAttribute (Html.Attributes.attribute "aria-label" label) ]
        { onPress = Just msg, label = text "×" }


{-| A button without a border, for an action to keep out of the way (Delete beside Rename) -}
quietButton : Color -> Msg -> String -> Element Msg
quietButton color msg label =
    Input.button [ paddingXY 12 6, Border.rounded 4, Font.color color, mouseOver [ Background.color hairline ] ]
        { onPress = Just msg, label = text label }


{-| Export writes the compact, canonical form; the menu beside it offers the core form, with
one shape per kind, as the importer reads it -}
exportButtons : Model -> Element Msg
exportButtons model =
    let
        choice form label hint =
            Input.button [ width fill, paddingXY 12 8, mouseOver [ Background.color hairline ] ]
                { onPress = Just (ExportYaml form)
                , label =
                    column [ spacing 2 ]
                        [ text label
                        , el [ Font.size 12, Font.color grey ] (text hint)
                        ]
                }

        menu =
            if model.exportMenu then
                column
                    [ alignRight
                    , moveDown 4
                    , Background.color white
                    , Border.width 1
                    , Border.color line
                    , Border.rounded 4
                    , Border.shadow { offset = ( 0, 2 ), size = 0, blur = 8, color = shadow }
                    , htmlAttribute (Html.Attributes.id "export-menu")
                    ]
                    [ choice "sugared" "Compact YAML" "The canonical form, as written to GitHub"
                    , choice "core" "Core form YAML" "One shape per kind, as the importer reads it"
                    ]

            else
                none
    in
    row [ below menu ]
        [ Input.button [ paddingXY 12 6, Border.roundEach { topLeft = 4, bottomLeft = 4, topRight = 0, bottomRight = 0 }, Border.width 1, Border.color line, mouseOver [ Background.color hairline ] ]
            { onPress = Just (ExportYaml "sugared"), label = text "Export YAML" }
        , Input.button
            -- as tall as Export YAML beside it: the caret alone is shorter than a line of text
            [ height fill
            , paddingXY 8 0
            , Border.roundEach { topLeft = 0, bottomLeft = 0, topRight = 4, bottomRight = 4 }
            , Border.widthEach { top = 1, bottom = 1, right = 1, left = 0 }
            , Border.color line
            , mouseOver [ Background.color hairline ]
            , htmlAttribute (Html.Attributes.attribute "aria-label" "Export options")
            ]
            { onPress = Just ToggleExportMenu, label = disclosure True }
        ]


{-| The triangle that opens and closes a list of members, and the Export menu's caret: drawn,
not a font's ▸ ▾, which most system fonts draw small and each a different size. It is filled
with the text colour (currentColor), so Font.color and mouseOver colour it. -}
disclosure : Bool -> Element msg
disclosure open =
    el [ centerY ]
        (html
            (Svg.svg [ SA.width "10", SA.height "10", SA.viewBox "0 0 10 10", Html.Attributes.attribute "aria-hidden" "true" ]
                [ Svg.polygon
                    [ SA.fill "currentColor"
                    , SA.points
                        (if open then
                            "0,2 10,2 5,8"

                         else
                            "2,0 8,5 2,10"
                        )
                    ]
                    []
                ]
            )
        )


topBar : Model -> Element Msg
topBar model =
    row [ width fill, paddingXY 16 12, spacing 16, Border.widthEach { bottom = 1, top = 0, left = 0, right = 0 }, Border.color line ]
        ([ link [ Font.semiBold, Font.color ink ]
            { url = "/"
            , label =
                row [ spacing 8 ]
                    [ image [ width (px 22), height (px 22) ] { src = "/ob.ico", description = "" }
                    , text "Orange Button Taxonomy Editor"
                    ]
            }
         ]
            ++ [ el [ width fill ] none ]
            ++ (case currentWorkspace model of
                    Just ws ->
                        [ -- the edit group: nothing until there is something to take back or save
                          row [ spacing 8 ]
                            [ if ws.history.undo + ws.history.redo > 0 then
                                row [ spacing 4 ] [ historyButton Undo "Undo" ws.history.undo, historyButton Redo "Redo" ws.history.redo ]

                              else
                                none
                            , if ws.changes.unsaved > 0 then
                                button [] OpenSave "Save to GitHub…"

                              else if ws.saved.pull == Nothing && ws.saved.branch /= Nothing then
                                button [] (OpenPullDialog "Update the taxonomy") "Open a pull request…"

                              else
                                none
                            ]
                        , exportButtons model
                        ]

                    Nothing ->
                        []
               )
            ++ [ case model.gitHub.user of
                    Just user ->
                        row [ spacing 8 ]
                            [ el [ Font.color grey, htmlAttribute (Html.Attributes.id "signed-in-as") ] (text ("@" ++ user.login))
                            , button [] SignOut "Sign out"
                            ]

                    Nothing ->
                        button [] OpenSignIn "Sign in to GitHub"
               ]
        )


{-| The open workspaces, as tabs along the bottom of the window like a spreadsheet's sheets,
with a + after them to open a file. The bar is the last row of the page's column, so the
views above shrink to make room and nothing is drawn under it. -}
workspaceTabs : Model -> Element Msg
workspaceTabs model =
    if Dict.isEmpty model.tabs then
        none

    else
        row
            [ width fill
            , paddingXY 12 0
            , spacing 2
            , Background.color hairline
            , Border.widthEach { top = 1, bottom = 0, left = 0, right = 0 }
            , Border.color line
            , htmlAttribute (Html.Attributes.id "workspace-tabs")
            , htmlAttribute (Html.Attributes.attribute "role" "navigation")
            , htmlAttribute (Html.Attributes.attribute "aria-label" "Workspaces")
            ]
            (List.map (\( db, tab ) -> workspaceTab (model.page == OnTab db) db tab) (Dict.toList model.tabs)
                ++ [ openFileTab ]
            )


{-| One tab: its title, a mark for unsaved changes, loading or a failure, and its × -}
workspaceTab : Bool -> String -> Tab -> Element Msg
workspaceTab active db tab =
    row
        ([ moveUp 1
         , Border.roundEach { topLeft = 0, topRight = 0, bottomLeft = 4, bottomRight = 4 }
         , mouseOver [ Background.color white ]
         , htmlAttribute (Html.Attributes.class "workspace-tab")
         ]
            ++ (if active then
                    [ Background.color white
                    , Font.color orange
                    , Font.semiBold
                    , Border.widthEach { top = 0, bottom = 1, left = 1, right = 1 }
                    , Border.color line
                    ]

                else
                    [ Font.color inkSoft, Border.width 1, Border.color clear ]
               )
        )
        [ link
            ([ paddingEach { top = 8, bottom = 8, left = 16, right = 4 } ]
                ++ (if active then
                        [ htmlAttribute (Html.Attributes.attribute "aria-current" "page") ]

                    else
                        []
                   )
            )
            { -- where it was left
              url = Route.toString (InWorkspace tab.source tab.params)
            , label =
                row []
                    [ text tab.title
                    , case tab.file of
                        Open ws ->
                            if ws.changes.unsaved > 0 then
                                text " ●"

                            else
                                none

                        Loading ->
                            text " …"

                        CouldNotOpen _ ->
                            el [ Font.color red, htmlAttribute (Html.Attributes.title "Could not be opened") ] (text " !")
                    ]
            }
        , Input.button
            [ paddingXY 6 2
            , Border.rounded 4
            , Font.color grey
            , Font.regular
            , mouseOver [ Background.color line ]
            , htmlAttribute (Html.Attributes.attribute "aria-label" ("Close " ++ tab.title))
            , htmlAttribute (Html.Attributes.title ("Close " ++ tab.title))
            ]
            { onPress = Just (CloseWorkspace db), label = text "×" }
        , el [ width (px 6) ] none
        ]


{-| What a tab shows when its file could not be opened. A file from disk is not tried again: its
text would only fail the same way. -}
failedView : String -> Tab -> String -> Element Msg
failedView db tab why =
    column [ width fill, height fill, padding 24, spacing 16 ]
        [ couldNotOpen tab.title why
        , case tab.source of
            Local _ ->
                button [] PickFile "Open a file…"

            _ ->
                button [] (OpenAgain db) "Try again"
        ]


couldNotOpen : String -> String -> Element Msg
couldNotOpen title err =
    paragraph [ width (fill |> maximum 720), htmlAttribute (Html.Attributes.attribute "role" "alert") ]
        [ text ("Could not open " ++ title ++ ": " ++ err) ]


{-| The start screen, where a new workspace is opened, as a + after the last tab, like a
spreadsheet's new sheet -}
openFileTab : Element Msg
openFileTab =
    link
        [ paddingXY 12 4
        , moveUp 1
        , Font.size 18
        , Font.color inkSoft
        , Border.rounded 4
        , mouseOver [ Background.color white ]
        , htmlAttribute (Html.Attributes.attribute "aria-label" "Open a taxonomy")
        , htmlAttribute (Html.Attributes.title "Open a taxonomy")
        ]
        { url = "/", label = text "+" }


historyButton : Msg -> String -> Int -> Element Msg
historyButton msg label n =
    if n == 0 then
        el [ paddingXY 12 6, Border.rounded 4, Border.width 1, Border.color line, Font.color faint ] (text label)

    else
        button [] msg (label ++ " (" ++ String.fromInt n ++ ")")


notices : Model -> Element Msg
notices model =
    column [ width fill ]
        [ case model.error of
            Just err ->
                row [ width fill, paddingXY 16 8, spacing 12, Background.color redTint ]
                    [ clamped 3 [] err, el [ alignTop ] (button [] DismissError "Dismiss") ]

            Nothing ->
                none
        , case ( model.status, model.page ) of
            ( Just status, OnTab _ ) ->
                el [ paddingXY 16 6, Font.color grey ] (text status)

            _ ->
                none
        ]


home : Model -> Element Msg
home model =
    column [ centerX, paddingXY 24 48, spacing 24, width (fill |> maximum 720) ]
        [ el [ Font.size 24, Font.semiBold ] (text "Orange Button Taxonomy Editor")
        , paragraph [ Font.color grey ]
            [ text "Browse and edit the Orange Button taxonomy. Open the taxonomy that comes with the editor, a file of your own, a branch from GitHub or a pull request. Edits stay in this browser tab until you export them or save them to a branch on GitHub." ]
        , row [ spacing 12 ]
            [ primaryButton OpenBundled "Open Master-OB-OpenAPI.yaml"
            , button [] PickFile "Open a file…"
            ]
        , sourceFormView model
        , pullsView model
        ]


{-| The taxonomy repository's open pull requests, each opened by a click -}
pullsView : Model -> Element Msg
pullsView model =
    let
        ( owner, name ) =
            taxonomyOwnerAndName model.gitHub
    in
    column [ spacing 8, width fill, paddingEach { top = 12, bottom = 0, left = 0, right = 0 }, htmlAttribute (Html.Attributes.id "open-pulls") ]
        [ el [ Font.size 16, Font.semiBold ] (text ("Pull requests in " ++ model.gitHub.taxonomyRepo))
        , case model.gitHub.pulls of
            Nothing ->
                el [ Font.color grey, Font.size 12 ] (text "Asking GitHub…")

            Just (Err err) ->
                paragraph [ Font.color grey, Font.size 12 ] [ text ("Could not list them: " ++ err) ]

            Just (Ok []) ->
                el [ Font.color grey, Font.size 12 ] (text "None are open.")

            Just (Ok pulls) ->
                column [ spacing 2, width fill ]
                    (List.map
                        (\pr ->
                            link [ width fill, paddingXY 8 6, Border.rounded 4, mouseOver [ Background.color hairline ] ]
                                { url = tabUrl model (Pull { owner = owner, repo = name, number = pr.number })
                                , label =
                                    row [ spacing 12, width fill ]
                                        [ el [ Font.color grey, Font.size 12 ] (text ("#" ++ String.fromInt pr.number))
                                        , paragraph [ Font.size 14 ]
                                            [ text pr.title
                                            , if pr.draft then
                                                el [ Font.color grey ] (text " (draft)")

                                              else
                                                none
                                            ]
                                        , el [ alignRight, Font.color grey, Font.size 12 ] (text ("@" ++ pr.author ++ " · " ++ pr.head))
                                        ]
                                }
                        )
                        pulls
                    )
        ]


{-| Opening from GitHub: owner, repository and ref, each with its suggestions -}
sourceFormView : Model -> Element Msg
sourceFormView model =
    column [ spacing 12, width fill, paddingEach { top = 12, bottom = 0, left = 0, right = 0 } ]
        [ el [ Font.size 16, Font.semiBold ] (text "From GitHub")
        , sourceFields StartForm model.gitHub model.startForm "source" "Open"
        , paragraph [ Font.color grey, Font.size 12 ]
            [ text "Suggestions are the taxonomy repository, its forks and you, when signed in. Paste a link to a GitHub branch into any field to fill all three, or a link to a pull request to open it." ]
        ]


{-| The owner, repository and ref fields of a source form, with their suggestions, and
the button that opens or compares; ids start with the prefix -}
sourceFields : FormPlace -> GitHubInfo -> SourceForm -> String -> String -> Element Msg
sourceFields place gitHub f prefix action =
    let
        field which id label w value =
            let
                shown =
                    shownSuggestions gitHub f which

                dropdown =
                    if List.isEmpty shown then
                        none

                    else
                        column
                            [ width (fill |> minimum 240)
                            , moveDown 2
                            , htmlAttribute (Html.Attributes.style "max-height" "260px")
                            , htmlAttribute (Html.Attributes.style "overflow-y" "auto")
                            , Background.color white
                            , Border.width 1
                            , Border.color line
                            , Border.rounded 4
                            , Border.shadow { offset = ( 0, 2 ), size = 0, blur = 6, color = shadow }
                            , htmlAttribute (Html.Attributes.attribute "role" "listbox")
                            , htmlAttribute (Html.Attributes.id (id ++ "-options"))
                            ]
                            (List.indexedMap
                                (\i ( v, note ) ->
                                    row
                                        ([ width fill
                                         , spacing 12
                                         , paddingXY 12 6
                                         , pointer
                                         , htmlAttribute (Html.Attributes.attribute "role" "option")
                                         , htmlAttribute (Html.Attributes.attribute "aria-selected" (if i == f.index then "true" else "false"))
                                         , htmlAttribute (Html.Events.preventDefaultOn "mousedown" (D.succeed ( SourcePick place which v, True )))
                                         ]
                                            ++ (if i == f.index then
                                                    [ Background.color orangeTint ]

                                                else
                                                    []
                                               )
                                        )
                                        [ el [ Font.size 12 ] (text v), el [ alignRight, Font.color grey, Font.size 12 ] (text note) ]
                                )
                                shown
                            )

                keys =
                    Html.Events.preventDefaultOn "keydown"
                        (D.field "key" D.string
                            |> D.andThen
                                (\k ->
                                    if List.member k [ "ArrowDown", "ArrowUp", "Enter" ] then
                                        D.succeed ( SourceKey place which k, True )

                                    else if k == "Escape" then
                                        D.succeed ( SourceKey place which k, False )

                                    else
                                        D.fail "typing"
                                )
                        )
            in
            el [ width (px w), below dropdown ]
                (Input.text
                    [ paddingXY 8 6
                    , htmlAttribute (Html.Attributes.id id)
                    , htmlAttribute (Html.Attributes.attribute "autocomplete" "off")
                    , htmlAttribute (Html.Attributes.attribute "spellcheck" "false")
                    , htmlAttribute keys
                    , Events.onFocus (SourceFocus place which)
                    , Events.onLoseFocus (SourceBlur place)
                    ]
                    { onChange = SourceInput place which
                    , text = value
                    , placeholder = Nothing
                    , label = Input.labelAbove [ Font.color grey, Font.size 12 ] (text label)
                    }
                )
    in
    wrappedRow [ spacing 12 ]
        [ field OwnerField (prefix ++ "-owner") "Owner" 170 f.owner
        , field RepoField (prefix ++ "-repo") "Repository" 220 f.repo
        , field RefField (prefix ++ "-ref") "Branch, tag or commit" 180 f.ref
        , el [ alignBottom ] (primaryButton (SourceSubmit place) action)
        ]


workspaceView : Model -> Tab -> Workspace -> Element Msg
workspaceView model tab ws =
    column [ width fill, height fill, minHeightZero ]
        [ case ws.saved.pull of
            Just pr ->
                pullBar model.gitHub pr

            Nothing ->
                none
        , row [ width fill, height fill, minHeightZero, clip ]
            [ leftPanel tab.params ws
            , rightPanel model tab ws
            ]
        ]


{-| The branch a save can commit onto: the workspace's, but for a pull request only when the
person signed in opened it. Anyone else's edits go to a branch of their own. -}
commitsOnto : GitHubInfo -> SavedState -> Maybe { repo : String, branch : String }
commitsOnto gitHub saved =
    case saved.pull of
        Just pr ->
            if Maybe.map .login gitHub.user == Just pr.author then
                saved.branch

            else
                Nothing

        Nothing ->
            saved.branch


{-| A pull request workspace's bar: what it is, where it stands, and reviewing and merging
it (design doc, GitHub integration, Pull requests) -}
pullBar : GitHubInfo -> PullInfo -> Element Msg
pullBar gitHub pr =
    let
        mine =
            Maybe.map .login gitHub.user == Just pr.author

        stateColor =
            case pr.state of
                "open" ->
                    openGreen
                "merged" ->
                    mergedPurple
                _ ->
                    grey

        standing =
            if pr.state /= "open" then
                ""

            else
                case ( pr.mergeable, pr.mergeableState ) of
                    ( Nothing, _ ) ->
                        "GitHub is still working out whether it can be merged."

                    ( Just False, _ ) ->
                        "It conflicts with " ++ pr.baseRef ++ "."

                    ( _, "blocked" ) ->
                        "Merging is blocked: a review or check that " ++ pr.baseRef ++ " requires is missing."

                    ( _, "behind" ) ->
                        "It is behind " ++ pr.baseRef ++ "."

                    ( _, "unstable" ) ->
                        "Some checks are failing."

                    _ ->
                        ""

        head =
            (if pr.headRepo == pr.repo then
                ""

             else
                (List.head (String.split "/" pr.headRepo) |> Maybe.withDefault pr.headRepo) ++ ":"
            )
                ++ pr.headRef
    in
    row
        [ width fill
        , paddingXY 16 8
        , spacing 12
        , Background.color wash
        , Border.widthEach { bottom = 1, top = 0, left = 0, right = 0 }
        , Border.color line
        , htmlAttribute (Html.Attributes.id "pull-bar")
        ]
        [ el [ paddingXY 8 4, Border.rounded 12, Background.color stateColor, Font.color white, Font.size 12 ] (text pr.state)
        , newTabLink [ Font.semiBold ] { url = pr.url, label = text ("#" ++ String.fromInt pr.number ++ " " ++ pr.title) }
        , el [ Font.color grey, Font.size 12 ] (text ("@" ++ pr.author ++ " · " ++ head ++ " → " ++ pr.baseRef))
        , el [ Font.color grey, Font.size 12, htmlAttribute (Html.Attributes.id "pull-standing") ] (text standing)
        , el [ width fill ] none
        , if pr.state == "open" && not mine then
            row [ spacing 8 ] [ button [] (OpenReview "APPROVE") "Approve…", button [] (OpenReview "REQUEST_CHANGES") "Request changes…" ]

          else
            none
        , if pr.state == "open" && pr.canMerge && pr.mergeable == Just True && gitHub.user /= Nothing then
            primaryButton OpenMerge "Merge…"

          else
            none
        , button [] RefreshPull "Refresh"
        ]



-- Left panel


{-| Filters as pills before the input; a list of completions under it while a word is
being typed. The keys the list needs are kept from the input; so is Backspace when it
takes back a pill. -}
searchBox : ListPage -> Element Msg
searchBox l =
    let
        box =
            l.searchBox

        shown =
            visibleCompletions l

        open =
            not (List.isEmpty shown)

        keys =
            Html.Events.preventDefaultOn "keydown"
                (D.field "key" D.string
                    |> D.andThen
                        (\k ->
                            if open && List.member k [ "ArrowDown", "ArrowUp", "Enter", "Tab" ] then
                                D.succeed ( SearchKey k, True )

                            else if k == "Escape" then
                                D.succeed ( SearchKey k, False )

                            else if k == "Backspace" && box.input == "" && not (List.isEmpty box.pills) then
                                D.succeed ( SearchKey k, True )

                            else
                                D.fail "typing"
                        )
                )

        pill i f =
            row [ spacing 4, paddingXY 8 4, Background.color orangeTint, Border.rounded 12, Font.size 12 ]
                [ el [ Font.family [ Font.monospace ] ] (text (Search.toText f))
                , closeMark ("Remove " ++ Search.toText f) (RemovePill i)
                ]

        option i ( chosen, note ) =
            row
                ([ width fill
                 , spacing 12
                 , paddingXY 12 6
                 , pointer
                 , htmlAttribute (Html.Attributes.attribute "role" "option")
                 , htmlAttribute (Html.Attributes.attribute "aria-selected" (if i == l.completionIndex then "true" else "false"))
                 , htmlAttribute (Html.Events.preventDefaultOn "mousedown" (D.succeed ( AcceptCompletion chosen, True )))
                 ]
                    ++ (if i == l.completionIndex then
                            [ Background.color orangeTint ]

                        else
                            []
                       )
                )
                [ el [ Font.family [ Font.monospace ], Font.size 12 ] (text chosen)
                , el [ alignRight, Font.color grey, Font.size 12 ] (text note)
                ]

        list =
            if open then
                column
                    [ width fill
                    , moveDown 2
                    , Background.color white
                    , Border.width 1
                    , Border.color line
                    , Border.rounded 4
                    , Border.shadow { offset = ( 0, 2 ), size = 0, blur = 6, color = shadow }
                    , htmlAttribute (Html.Attributes.attribute "role" "listbox")
                    , htmlAttribute (Html.Attributes.attribute "aria-label" "Completions")
                    ]
                    (List.indexedMap option shown)

            else
                none
    in
    -- One wrapping row, so the input follows the last pill and takes the rest of its line. The
    -- input comes first in the DOM, so adding or removing a pill never moves it (Elm would
    -- replace it and lose the focus); CSS order shows it after the pills.
    wrappedRow
        [ width fill
        , spacing 6
        , padding 4
        , Border.width 1
        , Border.color line
        , Border.rounded 4
        , below list
        , pointer
        , Events.onClick FocusSearch
        ]
        (el [ width (fill |> minimum 120), htmlAttribute (Html.Attributes.style "order" "1") ]
            (Input.text
                [ width fill
                , paddingXY 6 4
                , Border.width 0
                , htmlAttribute (Html.Attributes.id "search")
                , htmlAttribute keys
                , htmlAttribute (Html.Attributes.attribute "autocomplete" "off")
                , Events.onLoseFocus CloseCompletions
                , Events.onFocus SearchFocused
                ]
                { onChange = SearchChanged
                , text = box.input
                , placeholder =
                    -- always one, empty beside pills: elm-ui builds a different DOM without
                    -- it, which would replace the input and lose the focus
                    Just
                        (Input.placeholder []
                            (text
                                (if List.isEmpty box.pills then
                                    "Search schemas"

                                 else
                                    ""
                                )
                            )
                        )
                , label = Input.labelHidden "Search"
                }
            )
            :: List.indexedMap pill box.pills
        )


{-| How many edits a workspace's changes are -}
changeCount : Workspace -> Int
changeCount ws =
    ws.changes.own |> Maybe.map (.edits >> List.length) |> Maybe.withDefault 0


leftPanel : Params -> Workspace -> Element Msg
leftPanel p ws =
    let
        l =
            ws.list
    in
    column
        [ width (px 380)
        , height fill
        , minHeightZero
        , Border.widthEach { right = 1, left = 0, top = 0, bottom = 0 }
        , Border.color line
        ]
        [ column [ width fill, padding 12, spacing 8 ]
            [ searchBox l
            , crumbs l.trail
            , row [ width fill, Font.color grey, Font.size 12 ]
                [ text
                    (case l.count of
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
                , el [ alignRight, paddingXY 12 0 ]
                    (if changeCount ws > 0 then
                        actionLink grey (ShowChanges True) ("Changes (" ++ String.fromInt (changeCount ws) ++ ")")

                     else
                        -- no changes of its own: the view compares it with something else
                        el [ htmlAttribute (Html.Attributes.title "No changes. Compare it with another branch or workspace.") ]
                            (actionLink grey (ShowChanges True) "Compare…")
                    )
                , el [ paddingXY 12 0 ] (actionLink grey OpenNew "+ New schema")
                ]
            , case l.state of
                ListFailed err ->
                    paragraph [ Font.color red ] [ text err ]

                _ ->
                    none
            ]
        , column
            [ width fill
            , height fill
            , minHeightZero
            , scrollbarY
            , htmlAttribute (Html.Attributes.id "schema-list")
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
            (List.concatMap (listRows p ws []) l.rows
                ++ [ -- not while new rows are about to replace the ones shown
                     if l.state == Extending || (List.isEmpty l.rows && List.member l.state [ Replacing, Refreshing ]) then
                        el [ padding 12, Font.color grey ] (text "Loading…")

                     else
                        none
                   ]
            )
        ]


crumbs : List Crumb -> Element Msg
crumbs trail =
    if List.isEmpty trail then
        none

    else
        wrappedRow [ spacing 6, Font.size 12 ]
            (List.indexedMap
                (\i c -> el [ pointer, Font.color linkBlue, mouseOver [ Font.color linkHover ], Events.onClick (GoCrumb i) ] (text (c.label ++ " ›")))
                trail
            )


{-| A list of one kind says it once, by its heading: a tag on every row would repeat it, so
the row names it on hover (kindTitle) -}
mixedKindTag : List ( String, String ) -> String -> Element msg
mixedKindTag rows kind =
    if List.all (\( _, k ) -> k == kind) rows then
        none

    else
        kindTag kind


{-| A schema's kind where schemas are listed, spelled out: small, grey and after the name,
so the names lead. Every list of schemas shows it so (design doc, Visual design). -}
kindTag : String -> Element msg
kindTag kind =
    el [ Font.size 12, Font.color grey ] (text (kindLabel kind))


kindTitle : String -> Attribute msg
kindTitle kind =
    htmlAttribute (Html.Attributes.title (kindLabel kind))


{-| A row of the list, and under an open object or array the rows of its members, indented
a step for each level. The path is the row's and its open ancestors' names from the top. -}
listRows : Params -> Workspace -> List String -> T.ListRow -> List (Element Msg)
listRows p ws parents r =
    let
        path =
            parents ++ [ r.name ]

        expandable =
            r.kind == "object" || r.kind == "array"

        open =
            expandable && Set.member path ws.list.open

        members =
            if open then
                case Dict.get r.name ws.list.members of
                    Just [] ->
                        [ el [ paddingEach { left = 12 + 16 * List.length path + 20, right = 12, top = 4, bottom = 4 }, Font.size 12, Font.color grey ]
                            (text
                                (if r.kind == "array" then
                                    "no items"

                                 else
                                    "no members"
                                )
                            )
                        ]

                    Just rows ->
                        List.concatMap (listRows p ws path) rows

                    Nothing ->
                        [ el [ paddingEach { left = 12 + 16 * List.length path + 20, right = 12, top = 4, bottom = 4 }, Font.size 12, Font.color grey ] (text "Loading…") ]

            else
                []

        -- a line down from the open triangle's point to the last member, so it shows where
        -- the members end without indenting them further; drawn in front of the rows, whose
        -- backgrounds would hide it, and letting clicks through
        guide =
            el
                [ width (px 1)
                , height fill
                , moveRight (toFloat (12 + 16 * List.length parents + 5))
                , Background.color faint
                , htmlAttribute (Html.Attributes.style "pointer-events" "none")
                ]
                none
    in
    if List.isEmpty members then
        [ listRow ws p (List.length parents) expandable open path r ]

    else
        [ listRow ws p (List.length parents) expandable open path r
        , column [ width fill, inFront guide ] members
        ]


listRow : Workspace -> Params -> Int -> Bool -> Bool -> List String -> T.ListRow -> Element Msg
listRow ws p depth expandable open path r =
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
        , paddingEach { left = 16 * depth, right = 12, top = 0, bottom = 0 }
        , spacing 8
        , pointer
        , Events.onClick (Select r.name)
        , Background.color
            (if selected then
                orangeTint
             else
                white
            )
        , mouseOver [ Background.color wash ]
        ]
        [ -- the disclosure toggles the members without selecting the row; it takes the whole
          -- block left of the name, the row's height, so it needs no aim
          if expandable then
            el
                [ width (px 24)
                , height fill
                , paddingEach { left = 12, right = 2, top = 0, bottom = 0 }
                , Font.color grey
                , Font.size 12
                , mouseOver [ Font.color ink ]
                , htmlAttribute (Html.Events.stopPropagationOn "click" (D.succeed ( ToggleListMembers path, True )))
                , htmlAttribute
                    (Html.Attributes.title
                        (if open then
                            "Hide its " ++ membersWord r.kind

                         else
                            "Show its " ++ membersWord r.kind
                        )
                    )
                ]
                (disclosure open)

          else
            el [ width (px 24) ] none
        , el
            -- clip cuts at the text's line box, so the padding inside it keeps descenders (g, y);
            -- the row's own height comes from it, so the disclosure's block is the row's height
            ([ width fill, clip, paddingXY 0 8 ]
                ++ (if r.deprecated then
                        [ Font.strike, Font.color grey, htmlAttribute (Html.Attributes.title "deprecated") ]

                    else
                        []
                   )
            )
            (nameWithKind r.name r.kind)
        , if List.member r.name ws.changes.changed then
            el [ Font.color orange, Font.size 12, htmlAttribute (Html.Attributes.title "changed") ] (text "●")

          else
            none
        , if hard then
            el [ Font.color red, Font.semiBold ] (text "!")

          else
            none
        , -- the kind, quiet and right-aligned, so the names lead (design doc, Visual design)
          el [ width (px 64) ] (el [ alignRight ] (kindTag r.kind))
        ]


membersWord : String -> String
membersWord kind =
    if kind == "array" then
        "items"

    else
        "members"


{-| What an object or array name ends with where schemas are listed: {} for an object, [] for
an array, as in JSON -}
kindSuffix : String -> String
kindSuffix kind =
    case kind of
        "object" ->
            "{}"

        "array" ->
            "[]"

        _ ->
            ""


{-| A kind's suffix in grey, a little apart from the name, in the system monospace fonts
(.braces in index.html), whose braces and brackets are full width in every OS -}
suffixHtml : String -> List (Html.Html msg)
suffixHtml suffix =
    if suffix == "" then
        []

    else
        [ Html.span [ Html.Attributes.class "braces", Html.Attributes.style "color" (cssColor grey), Html.Attributes.style "margin-left" "0.2em" ] [ Html.text suffix ] ]


{-| A schema's name with its kind's suffix, the suffix grey -}
nameWithKind : String -> String -> Element msg
nameWithKind name kind =
    case kindSuffix kind of
        "" ->
            text name

        suffix ->
            -- one run of text, so it clips and copies as one name
            html (Html.span [] (Html.span [] [ Html.text name ] :: suffixHtml suffix))



-- Right panel


rightPanel : Model -> Tab -> Workspace -> Element Msg
rightPanel model tab ws =
    column [ width fill, height fill, minHeightZero, scrollbarY, padding 24, spacing 16 ]
        (if tab.params.changes then
            changesView model tab ws

         else
            case ws.schema of
                Nothing ->
                    [ overview tab ws ]

                Just page ->
                    let
                        ctx =
                            { editing = model.editing, page = page }
                    in
                    case page.header of
                        Asking ->
                            [ el [ Font.color grey ] (text ("Loading " ++ page.name ++ "…")) ]

                        NoSuchSchema ->
                            [ el [ Font.color grey ] (text ("There is no schema named " ++ page.name ++ ".")) ]

                        Found header ->
                            [ headerView ctx ws header
                            , tabBar model.editing tab.params.tab
                            , case tab.params.tab of
                                Details ->
                                    details ctx header

                                UsedBy ->
                                    usedByView ctx.page

                                Example ->
                                    exampleView ctx.page

                                OpenApi ->
                                    definitionView ctx.page.definition
                            ]
        )


{-| With no schema chosen, what the file holds and what needs attention: its schemas by kind,
then its warnings and problems by rule and kind. Every number opens the list of those
schemas (design doc, Visual design) -}
overview : Tab -> Workspace -> Element Msg
overview tab ws =
    let
        all =
            Dict.values ws.problems |> List.concat

        ofSeverity severity =
            List.filter (\x -> x.severity == severity) all

        summary =
            ws.overview

        warnings =
            List.length (ofSeverity "soft")

        problems =
            List.length (ofSeverity "hard")

        counted n one many =
            thousands n ++ " " ++ (if n == 1 then one else many)
    in
    column [ width fill, spacing 32 ]
        [ column [ width fill, spacing 8 ]
            [ el [ Font.size 24, Font.semiBold ] (text tab.title)
            , paragraph []
                ((case summary of
                    Just sm ->
                        [ text (counted (Dict.size sm.kinds) "schema" "schemas" ++ ", ") ]

                    Nothing ->
                        []
                 )
                    ++ [ if warnings == 0 then
                            text "no warnings"

                         else
                            el [ Font.color amber ] (text (counted warnings "warning" "warnings"))
                       , text ", "
                       , if problems == 0 then
                            text "no problems"

                         else
                            searchLink [ Font.color red ] "problems" (counted problems "problem" "problems")
                       , text ". Choose a schema from the list, or follow a number below."
                       ]
                    ++ origin tab.source ws.saved
                )
            ]
        , case summary of
            Just sm ->
                wrappedRow [ spacing 48, width fill ]
                    (kindsTable sm
                        :: List.filterMap (\( title, color, severity ) -> rulesTable sm title color (ofSeverity severity))
                            [ ( "Problems", red, "hard" ), ( "Warnings", amber, "soft" ) ]
                    )

            Nothing ->
                el [ Font.color grey ] (text "Counting…")
        , countedSection "Changes"
            (changeCount ws)
            [ if changeCount ws == 0 then
                el [ Font.color grey ] (text "No edits since it was opened.")

              else
                row [ spacing 8 ] [ text ((if changeCount ws == 1 then "One edit" else thousands (changeCount ws) ++ " edits") ++ " since it was opened."), actionLink linkBlue (ShowChanges True) "Show the change log" ]
            ]
        ]


{-| The kinds in the order of the list's tags, each a search -}
overviewKinds : List ( String, String )
overviewKinds =
    [ ( "element", "element" ), ( "item_type", "item type" ), ( "object", "object" ), ( "array", "array" ) ]


kindsTable : Overview -> Element Msg
kindsTable sm =
    let
        count k =
            Dict.values sm.kinds |> List.filter ((==) k) |> List.length

        most =
            overviewKinds |> List.map (Tuple.first >> count) |> List.maximum |> Maybe.withDefault 1 |> max 1
    in
    column [ spacing 8, alignTop ]
        [ countedHeading "Schemas" (Dict.size sm.kinds)
        , numberTable
            [ ( "Kind", px 90, False ), ( "Count", px 56, True ), ( "", px 130, False ) ]
            (List.map
                (\( k, label ) ->
                    [ text label
                    , searchLink [] ("kind:" ++ k) (thousands (count k))
                    , -- the count's share of the largest, so kinds compare at a glance
                      el [ width (px (round (130 * toFloat (count k) / toFloat most))), height (px 6), centerY, Background.color lineStrong, Border.rounded 2 ] none
                    ]
                )
                overviewKinds
            )
        , paragraph [ Font.size 12, Font.color grey ]
            [ text
                (if sm.deprecated == 0 then
                    "None deprecated. "

                 else
                    ""
                )
            , if sm.deprecated == 0 then
                none

              else
                searchLink [] "deprecated" (thousands sm.deprecated ++ " deprecated. ")
            , text "The list leaves out item types: search "
            , searchLink [ Font.family [ Font.monospace ] ] "kind:any" "kind:any"
            , text " to see them."
            ]
        ]


{-| A rule of the checks as the overview names it, the search that lists the schemas that
break it, and the kinds it can apply to -}
ruleInOverview : String -> ( String, Maybe String, List String )
ruleInOverview rule =
    case rule of
        "empty_description" ->
            ( "No description", Just "undescribed", List.map Tuple.first overviewKinds )

        "unused" ->
            ( "Used by nothing", Just "unused", [ "element", "item_type" ] )

        "no_primitives" ->
            ( "No primitives", Nothing, [ "item_type" ] )

        "name_case" ->
            ( "Not upper camel case", Nothing, List.map Tuple.first overviewKinds )

        "name_characters" ->
            ( "Name has other characters", Nothing, List.map Tuple.first overviewKinds )

        _ ->
            ( String.replace "_" " " rule |> (\r -> String.toUpper (String.left 1 r) ++ String.dropLeft 1 r), Nothing, List.map Tuple.first overviewKinds )


{-| Problems or warnings by rule and kind; nothing when there are none -}
rulesTable : Overview -> String -> Color -> List T.Problem -> Maybe (Element Msg)
rulesTable sm title color found =
    if List.isEmpty found then
        Nothing

    else
        let
            rules =
                found |> List.map .rule |> Set.fromList |> Set.toList

            cell rule ( k, _ ) =
                let
                    ( _, filter, applies ) =
                        ruleInOverview rule

                    n =
                        found |> List.filter (\x -> x.rule == rule && Dict.get x.name sm.kinds == Just k) |> List.length
                in
                if not (List.member k applies) then
                    -- the rule never applies to this kind
                    el [ Font.color faint ] (text "–")

                else if n == 0 then
                    el [ Font.color faint ] (text "0")

                else
                    searchLink [] (Maybe.withDefault "problems" filter ++ " kind:" ++ k) (thousands n)
        in
        Just
            (column [ spacing 8, alignTop ]
                [ row [ spacing 8, Font.size 16 ]
                    [ el [ Font.semiBold ] (text title), el [ Font.color color ] (text (thousands (List.length found))) ]
                , numberTable
                    (( "Rule", px 130, False ) :: List.map (\( _, label ) -> ( label, px 64, True )) overviewKinds ++ [ ( "All", px 48, True ) ])
                    (List.map
                        (\rule ->
                            let
                                ( label, _, _ ) =
                                    ruleInOverview rule
                            in
                            text label
                                :: List.map (cell rule) overviewKinds
                                ++ [ text (thousands (List.length (List.filter (\x -> x.rule == rule) found))) ]
                        )
                        rules
                    )
                , el [ Font.size 12, Font.color grey ] (text "Each number lists those schemas.")
                ]
            )


{-| A small table of figures: numeric columns, header included, are set to the right, so
the digits line up (design doc, Visual design) -}
numberTable : List ( String, Length, Bool ) -> List (List (Element Msg)) -> Element Msg
numberTable columns rows =
    let
        cellOf ( _, w, numeric ) pad content =
            el [ width w, paddingEach pad, htmlAttribute (Html.Attributes.style "min-width" "0") ]
                (el
                    [ if numeric then
                        alignRight

                      else
                        alignLeft
                    , htmlAttribute (Html.Attributes.style "font-variant-numeric" "tabular-nums")
                    ]
                    content
                )
    in
    column []
        (ruledRow line [ Font.size 12, Font.color grey, spacing 12 ] (List.map (\c -> let ( label, _, _ ) = c in cellOf c { top = 0, bottom = 6, left = 0, right = 0 } (text label)) columns)
            :: List.map
                (\cells ->
                    ruledRow hairline [ spacing 12 ] (List.map2 (\c content -> cellOf c { top = 6, bottom = 6, left = 0, right = 0 } content) columns cells)
                )
                rows
        )


searchLink : List (Attribute Msg) -> String -> String -> Element Msg
searchLink attrs q label =
    el ([ pointer, Font.color linkBlue, mouseOver [ Font.color linkHover ], htmlAttribute (Html.Attributes.class "link"), Events.onClick (SearchFor q) ] ++ attrs) (text label)


thousands : Int -> String
thousands n =
    let
        go s =
            if String.length s <= 3 then
                s

            else
                go (String.dropRight 3 s) ++ "," ++ String.right 3 s
    in
    if n < 0 then
        "-" ++ go (String.fromInt (abs n))

    else
        go (String.fromInt n)


origin : Source -> SavedState -> List (Element Msg)
origin source saved =
        [ case ( source, saved.origin ) of
            ( GitHub g, Just o ) ->
                text (" Opened from " ++ o.path ++ " in " ++ g.owner ++ "/" ++ g.repo ++ " at " ++ g.ref ++ " (" ++ String.left 7 o.commit ++ ").")

            ( Pull g, Just o ) ->
                text
                    (" Opened from "
                        ++ o.path
                        ++ " in "
                        ++ g.owner
                        ++ "/"
                        ++ g.repo
                        ++ " at pull request #"
                        ++ String.fromInt g.number
                        ++ " ("
                        ++ String.left 7 o.commit
                        ++ ")."
                        ++ (if saved.baseUnreadable then
                                " Its base holds no taxonomy the editor reads, so changes are counted from here."

                            else
                                " Changes are counted from where its branch left the base."
                           )
                    )

            _ ->
                none
        ]


{-| What the right panel's views of a schema need: the schema, and whether it is being edited -}
type alias Context =
    { editing : Bool
    , page : SchemaPage
    }


headerView : Context -> Workspace -> T.Header -> Element Msg
headerView ctx ws header =
    column [ width fill, spacing 12 ]
        [ row [ spacing 12, width fill ]
            [ el [ Font.size 24, Font.semiBold ] (text header.name)
            , kindLine ctx header
            , if header.deprecated then
                deprecatedTag

              else
                none
            , if ctx.editing then
                row [ alignRight, spacing 12 ]
                    [ Input.checkbox [ Font.size 14 ]
                        { onChange = \b -> ApplyEdit (Edit.SetDeprecated header.name b)
                        , icon = Input.defaultCheckbox
                        , checked = header.deprecated
                        , label = Input.labelRight [] (text "Deprecated")
                        }
                    , button [] OpenRename "Rename…"
                    , quietButton red OpenDelete "Delete…"
                    ]

              else
                none
            ]
        , if ctx.editing && header.kind == "element" then
            adder ctx header AllOf "Add an item type"

          else
            none
        , if ctx.editing then
            -- out by the box's border and padding, so the text stays where it is read
            column [ width fill, spacing 6, moveLeft 7 ]
                [ inPlaceField ctx "Description" "Add a description" [] FDescription
                , inPlaceField ctx "Usage tips" "Add usage tips" [] FUsageTips
                ]

          else
            column [ width fill, spacing 12 ]
                [ if header.description == "" then
                    -- the warning, said once, where the description would be
                    el [ Font.color amber ] (text "No description.")

                  else
                    paragraph [] [ text header.description ]
                , if header.usageTips == "" then
                    none

                  else
                    paragraph [ Font.color grey ] [ el [ Font.semiBold ] (text "Usage tips: "), text header.usageTips ]
                ]
        , column [ spacing 4 ]
            (Dict.get header.name ws.problems
                |> Maybe.withDefault []
                -- said where the description would be, or by the empty field's prompt
                |> List.filter (\x -> x.detail /= "has no description")
                |> List.map
                    (\x ->
                        paragraph
                            [ Font.size 12
                            , Font.color
                                (if x.severity == "hard" then
                                    red

                                 else
                                    amber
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


{-| The schema's kind in muted text beside its name; an element's item types follow it, so
they are shown once (design doc, Visual design). Editing, each item type has a remove
button, and the adder under the title row adds one. -}
kindLine : Context -> T.Header -> Element Msg
kindLine ctx header =
    let
        itemTypes =
            if header.kind == "element" then
                List.filter (\r -> r.relation == "allOf") ctx.page.references

            else
                []

        itemType r =
            row [ spacing 2 ]
                [ mutedLink ("in:" ++ header.name) r.name
                , if ctx.editing then
                    Input.button
                        [ Font.color grey
                        , mouseOver [ Font.color ink ]
                        , paddingXY 4 0
                        , htmlAttribute (Html.Attributes.attribute "aria-label" ("Remove " ++ r.name))
                        , htmlAttribute (Html.Attributes.title ("Remove " ++ r.name))
                        ]
                        { onPress =
                            Just
                                (ApplyEdit
                                    (Edit.RemoveReference { parent = header.name, relation = AllOf, child = r.name })
                                )
                        , label = text "×"
                        }

                  else
                    none
                ]
    in
    row [ Font.size 12, Font.color grey, spacing 6 ]
        (text (kindLabel header.kind)
            :: (if List.isEmpty itemTypes then
                    []

                else
                    text "·" :: List.intersperse (text "+") (List.map itemType itemTypes)
               )
        )


{-| A link that reads as text until hovered: for links that sit in muted lines and in
tables where every cell links -}
mutedLink : String -> String -> Element Msg
mutedLink q name =
    el [ pointer, mouseOver [ Font.color linkBlue ], Events.onClick (Drill q name) ] (text name)


{-| Text wrapped and cut to so many lines, with an ellipsis; the whole text shows on hover -}
clamped : Int -> List (Attribute msg) -> String -> Element msg
clamped lines attrs s =
    el ([ width fill, alignTop, htmlAttribute (Html.Attributes.style "min-width" "0"), htmlAttribute (Html.Attributes.title s) ] ++ attrs)
        (html
            (Html.div
                [ Html.Attributes.style "display" "-webkit-box"
                , Html.Attributes.style "-webkit-line-clamp" (String.fromInt lines)
                , Html.Attributes.style "-webkit-box-orient" "vertical"
                , Html.Attributes.style "overflow" "hidden"
                , Html.Attributes.style "white-space" "normal"
                , Html.Attributes.style "line-height" "1.4"
                ]
                [ Html.text s ]
            )
        )


{-| Text cut to one line with an ellipsis; the whole text shows on hover -}
oneLine : List (Attribute msg) -> String -> Element msg
oneLine attrs s =
    el ([ width fill, htmlAttribute (Html.Attributes.style "min-width" "0"), htmlAttribute (Html.Attributes.title s) ] ++ attrs)
        (html
            (Html.div
                [ Html.Attributes.style "white-space" "nowrap"
                , Html.Attributes.style "overflow" "hidden"
                -- elm-ui's line height is tight, so the clip would cut descenders
                , Html.Attributes.style "line-height" "1.4"
                , Html.Attributes.style "text-overflow" "ellipsis"
                ]
                [ Html.text s ]
            )
        )


deprecatedTag : Element msg
deprecatedTag =
    el [ Font.size 12, paddingXY 6 2, Border.width 1, Border.rounded 4, Border.color grey, Font.color grey ]
        (text "deprecated")


onKey : String -> Msg -> Attribute Msg
onKey key msg =
    htmlAttribute
        (Html.Events.on "keydown"
            (D.field "key" D.string
                |> D.andThen
                    (\k ->
                        if k == key then
                            D.succeed msg

                        else
                            D.fail "another key"
                    )
            )
        )


{-| An input whose edit applies when it loses focus. A rejected edit keeps the text,
outlined, with the reason under it and a Revert button; Escape reverts too. -}
textField : Context -> Bool -> String -> Field -> Element Msg
textField ctx multiline label field =
    textFieldWith ctx
        multiline
        (if label == "" then
            Input.labelHidden "value"

         else
            Input.labelAbove [ Font.color grey, Font.size 12 ] (text label)
        )
        Nothing
        []
        field


{-| A field edited where its text is read: no label above it (screen readers have its name)
and a faint box, so Edit mode moves nothing (design doc, Visual design) -}
inPlaceField : Context -> String -> String -> List (Attribute Msg) -> Field -> Element Msg
inPlaceField ctx label hint attrs =
    textFieldWith ctx
        True
        (Input.labelHidden label)
        (Just (Input.placeholder [ Font.color grey ] (text hint)))
        ([ paddingXY 6 4, Border.color line, Border.rounded 4, focused [ Border.color linkBlue ] ] ++ attrs)


{-| A table cell edited in place: its text sits where the column's other text does, and its
box shows only on hover or focus, so a table of them still reads as a table (design doc,
Visual design) -}
cellField : Context -> String -> Field -> Element Msg
cellField ctx label field =
    el [ width fill, moveLeft 7 ]
        (textFieldWith ctx
            False
            (Input.labelHidden label)
            Nothing
            [ paddingXY 6 4
            , Border.color clear
            , Background.color clear
            , focused [ Border.color linkBlue, Background.color white ]
            , Border.rounded 4
            , mouseOver [ Border.color lineStrong ]
            ]
            field
        )


textFieldWith : Context -> Bool -> Input.Label Msg -> Maybe (Input.Placeholder Msg) -> List (Attribute Msg) -> Field -> Element Msg
textFieldWith ctx multiline labelEl placeholder extra field =
    let
        err =
            Dict.get (fieldKey field) ctx.page.drafts |> Maybe.andThen .error

        attrs =
            [ width fill, paddingXY 8 6, Events.onLoseFocus (CommitDraft field), onKey "Escape" (RevertDraft field) ]
                ++ extra
                ++ (case err of
                        Just _ ->
                            [ Border.color red, Border.width 2 ]

                        Nothing ->
                            []
                   )
    in
    column [ width fill, spacing 4 ]
        [ if multiline then
            Input.multiline attrs { onChange = DraftChanged field, text = fieldValue ctx.page field, placeholder = placeholder, label = labelEl, spellcheck = True }

          else
            Input.text attrs { onChange = DraftChanged field, text = fieldValue ctx.page field, placeholder = placeholder, label = labelEl }
        , case err of
            Just e ->
                -- Revert first, where it stays in reach however long the reason
                row [ spacing 8, Font.size 12, width fill ] [ el [ alignTop ] (button [] (RevertDraft field) "Revert"), clamped 3 [ Font.color red ] e ]

            Nothing ->
                none
        ]


tabBar : Bool -> SchemaTab -> Element Msg
tabBar editing current =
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
                    , if tab == current then
                        Font.semiBold

                      else
                        Font.regular
                    ]
                    (text label)
            )
            [ ( Details, "Details" ), ( UsedBy, "Used by" ), ( Example, "Example" ), ( OpenApi, "OpenAPI" ) ]
            ++ [ el [ alignRight, paddingXY 0 4 ]
                    (button
                        []
                        ToggleEditing
                        (if editing then
                            "Done"

                         else
                            "Edit"
                        )
                    )
               ]
        )


section : String -> List (Element Msg) -> Element Msg
section title body =
    column [ width fill, spacing 8 ] (el [ Font.semiBold, Font.size 16 ] (text title) :: body)


{-| A heading with how many things are under it: the count grey, after the title, as in
"From Device 22", so the title leads (design doc, Visual design) -}
countedHeading : String -> Int -> Element msg
countedHeading title n =
    row
        [ spacing 8
        , Font.size 16
        , htmlAttribute (Html.Attributes.attribute "role" "heading")
        , htmlAttribute (Html.Attributes.attribute "aria-label" (title ++ " " ++ String.fromInt n))
        ]
        [ el [ Font.semiBold ] (text title), el [ Font.color grey ] (text (thousands n)) ]


countedSection : String -> Int -> List (Element Msg) -> Element Msg
countedSection title n body =
    column [ width fill, spacing 8 ] (countedHeading title n :: body)


schemaLink : String -> String -> Element Msg
schemaLink q name =
    el [ pointer, Font.color linkBlue, mouseOver [ Font.color linkHover ], Events.onClick (Drill q name) ] (text name)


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


actionLink : Color -> Msg -> String -> Element Msg
actionLink color msg label =
    el [ pointer, Font.size 12, Font.color color, mouseOver [ Font.color linkHover ], Events.onClick msg ] (text label)


{-| An action on one row of a table, shown while the row is hovered where there is hover
(index.html), so a table of Remove links reads as the table it is -}
rowAction : Color -> Msg -> String -> Element Msg
rowAction color msg label =
    el [ htmlAttribute (Html.Attributes.class "row-action") ] (actionLink color msg label)


{-| Remove for a reference of the schema's own; an inherited one is edited on the schema it
comes from -}
referenceAction : T.Header -> T.Reference -> Element Msg
referenceAction header r =
    if r.via == header.name then
        rowAction red
            (ApplyEdit
                (Edit.RemoveReference
                    { parent = header.name
                    , relation = Edit.relationFromString r.relation |> Maybe.withDefault AllOf
                    , child = r.name
                    }
                )
            )
            "Remove"

    else
        -- an inherited one is edited where it comes from, which its "From" heading links to
        none


{-| How an array's items are chosen: one schema, or all, one or any of several. One schema
is offered only while there is at most one. -}
itemsAreChoice : Int -> Relation -> (Relation -> Msg) -> Element Msg
itemsAreChoice count current onChange =
    Input.radioRow [ spacing 16 ]
        { onChange = onChange
        , selected = Just current
        , label = Input.labelAbove [ Font.color grey, Font.size 12, paddingXY 0 4 ] (text "Items are")
        , options =
            [ Input.option AllOf
                (text
                    (if count <= 1 then
                        "one schema"

                     else
                        "all of"
                    )
                )
            , Input.option OneOf (text "one of")
            , Input.option AnyOf (text "any of")
            ]
        }


{-| An object's variants: a value of it is also one (oneOf) or at least one (anyOf) of these
objects, its own and those it inherits. Editing, it gets more of its relation, or switches
between the two; with none of its own, either can start the list. -}
variantsSection : Context -> T.Header -> List T.Reference -> List T.Reference -> (List T.Reference -> Element Msg) -> Element Msg
variantsSection ctx header own inherited refList =
    let
        ownRelation =
            List.head own |> Maybe.andThen (.relation >> Edit.relationFromString)

        hint relation =
            el [ Font.color grey, Font.size 12 ]
                (text
                    (if relation == "oneOf" then
                        "A value is also exactly one of these objects"

                     else
                        "A value is also at least one of these objects"
                    )
                )

        lists =
            [ "oneOf", "anyOf" ]
                |> List.filterMap
                    (\relation ->
                        case List.filter (\r -> r.relation == relation) (own ++ inherited) of
                            [] ->
                                Nothing

                            rs ->
                                Just (column [ spacing 8 ] [ hint relation, refList (List.sortBy .name rs) ])
                    )

        title =
            case List.map .relation (own ++ inherited) |> List.head of
                Just relation ->
                    "Variants: " ++ String.toLower (relationLabel relation)

                Nothing ->
                    "Variants"
    in
    if List.isEmpty lists && not ctx.editing then
        none

    else
        section title
            (lists
                ++ (if not ctx.editing then
                        []

                    else
                        case ownRelation of
                            Just relation ->
                                let
                                    other =
                                        if relation == OneOf then
                                            AnyOf

                                        else
                                            OneOf
                                in
                                [ adder ctx header relation "Add a variant"
                                , actionLink linkBlue
                                    (ApplyEdit (Edit.SetRelation { parent = header.name, from = relation, to = other }))
                                    ("Make it " ++ String.toLower (relationLabel (Edit.relationToString other)))
                                ]

                            Nothing ->
                                [ adder ctx header OneOf "Add a variant: one of"
                                , adder ctx header AnyOf "Add a variant: any of"
                                ]
                   )
            )


{-| Adding a reference: a link that opens a picker offering only allowed kinds -}
adder : Context -> T.Header -> Relation -> String -> Element Msg
adder ctx header relation label =
    if not ctx.editing then
        none

    else
        case ctx.page.picker of
            Just picker ->
                if picker.relation == relation then
                    pickerView picker

                else
                    actionLink linkBlue (OpenPicker relation) ("+ " ++ label)

            Nothing ->
                actionLink linkBlue (OpenPicker relation) ("+ " ++ label)


pickerView : Picker -> Element Msg
pickerView picker =
    column [ spacing 6, width (fill |> maximum 440), padding 12, Border.width 1, Border.color line, Border.rounded 6 ]
        [ Input.text [ paddingXY 8 6, htmlAttribute (Html.Attributes.autofocus True), onKey "Escape" ClosePicker ]
            { onChange = PickerText
            , text = picker.text
            , placeholder = Just (Input.placeholder [] (text "Type part of a name"))
            , label = Input.labelHidden "Schema"
            }
        , column (suggestionBox "picker-options" ForPicker)
            (List.map
                (\( n, k ) ->
                    row
                        [ width fill
                        , spacing 8
                        , paddingXY 4 4
                        , pointer
                        , mouseOver [ Background.color wash ]
                        , Events.onClick (PickSchema n)
                        , kindTitle k
                        ]
                        [ text n, mixedKindTag picker.suggestions k ]
                )
                picker.suggestions
            )
        , case picker.error of
            Just e ->
                paragraph [ Font.color red, Font.size 12 ] [ text e ]

            Nothing ->
                none
        , button [] ClosePicker "Cancel"
        ]


{-| A list of suggestions that scrolls inside itself and loads its next page near the end -}
suggestionBox : String -> SuggestFor -> List (Attribute Msg)
suggestionBox id for =
    [ width fill
    -- in CSS: elm-ui gives a column's children flex-basis 0px and min-height: min-content,
    -- which beats any maximum height, so the list would grow to all its rows. Its own
    -- height then, up to the maximum:
    , minHeightZero
    , htmlAttribute (Html.Attributes.style "flex" "0 0 auto")
    , htmlAttribute (Html.Attributes.style "max-height" "280px")
    , htmlAttribute (Html.Attributes.style "overflow-y" "auto")
    , htmlAttribute (Html.Attributes.id id)
    , htmlAttribute
        (Html.Events.on "scroll"
            (D.map3 Scroll
                (D.at [ "target", "scrollTop" ] D.float)
                (D.at [ "target", "scrollHeight" ] D.float)
                (D.at [ "target", "clientHeight" ] D.float)
                |> D.map (SuggestionsScrolled for)
            )
        )
    ]


details : Context -> T.Header -> Element Msg
details ctx header =
    let
        refs =
            ctx.page.references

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
                            [ schemaLink drillQ r.name
                            , kindTag r.kind
                            , if r.via /= header.name then
                                el [ Font.color grey, Font.size 12 ] (text ("through " ++ r.via))

                              else
                                none
                            , if ctx.editing then
                                referenceAction header r

                              else
                                none
                            ]
                    )
                    rs
                )
    in
    column
        (width fill
            :: spacing 24
            :: (if header.kind == "object" then
                    -- Members takes what is left of the window and scrolls inside it
                    restOfHeight

                else
                    []
               )
        )
        (case header.kind of
            "element" ->
                -- its item types are in the header's kind line
                [ valueCard ctx header ]

            "item_type" ->
                [ valueCard ctx header
                , if List.isEmpty (refs |> List.filter (\r -> r.relation == "allOf")) && not ctx.editing then
                    none

                  else
                    section "Composes" [ refList (own "allOf" ++ inherited "allOf"), adder ctx header AllOf "Compose an item type" ]
                ]

            "object" ->
                [ let
                    parents =
                        own "allOf" ++ inherited "allOf"

                    shown =
                        parents
                  in
                  if List.isEmpty shown then
                    if ctx.editing then
                        adder ctx header AllOf "Inherit from an object"

                    else
                        none

                  else
                    section "All of" [ refList shown, adder ctx header AllOf "Inherit from an object" ]
                , column [ width fill, spacing 8, htmlAttribute (Html.Attributes.style "flex" "0 1 auto"), minHeightZero ]
                    [ countedHeading "Members" (List.length (own "properties" ++ inherited "properties"))
                    , membersTable ctx header (adder ctx header Properties "Add a member") (own "properties" ++ inherited "properties")
                    ]
                , variantsSection ctx header (own "oneOf" ++ own "anyOf") (inherited "oneOf" ++ inherited "anyOf") refList
                ]

            _ ->
                let
                    used =
                        [ "allOf", "oneOf", "anyOf" ] |> List.filter (\r -> not (List.isEmpty (own r)))

                    addRelation =
                        used |> List.head |> Maybe.andThen Edit.relationFromString |> Maybe.withDefault AllOf

                    count =
                        List.length (own (Edit.relationToString addRelation))
                in
                [ if ctx.editing then
                    itemsAreChoice count
                        addRelation
                        (\to -> ApplyEdit (Edit.SetRelation { parent = header.name, from = addRelation, to = to }))

                  else
                    none
                , column [ spacing 16 ]
                    (List.map
                        (\relation ->
                            -- one line, as an element's value is: "Array of Device obj"
                            row [ spacing 12, Font.size 16 ]
                                [ el [ Font.semiBold, alignTop ]
                                    (text
                                        (if relation == "allOf" && count <= 1 then
                                            "Array of"

                                         else
                                            "Array of " ++ String.toLower (relationLabel relation)
                                        )
                                    )
                                , el [ alignTop ] (refList (own relation))
                                ]
                        )
                        used
                    )
                , adder ctx header addRelation "Add"
                ]
        )


{-| An object's members, one line each, its own and those it inherits together: elements,
then objects, then arrays, each by name. The name links and reads as text until hovered,
with {} after an object's and [] after an array's; an inherited member names the object it
comes from in grey. The value says what a document holds there ("string · 11 unit enumeration constants",
"array of Warranty"). In Edit mode its own have a remove action, and the adder is last. -}
membersTable : Context -> T.Header -> Element Msg -> List T.Reference -> Element Msg
membersTable ctx header addMember members =
    let
        name =
            header.name

        ordered =
            List.sortBy (\r -> ( kindOrder r.kind, r.name )) members

        -- the name gives way to "from …", cut with an ellipsis, whole on hover
        nameCell r =
            el [ width fill, htmlAttribute (Html.Attributes.style "min-width" "0"), htmlAttribute (Html.Attributes.title (r.name ++ kindSuffix r.kind)) ]
                (html
                    (Html.div [ Html.Attributes.style "display" "flex", Html.Attributes.style "gap" "8px", Html.Attributes.style "align-items" "baseline", Html.Attributes.style "line-height" "1.4" ]
                        (Html.span
                            [ Html.Attributes.class "member-ref"
                            , Html.Attributes.style "cursor" "pointer"
                            , Html.Attributes.style "white-space" "nowrap"
                            , Html.Attributes.style "overflow" "hidden"
                            , Html.Attributes.style "text-overflow" "ellipsis"
                            , Html.Attributes.style "min-width" "0"
                            , Html.Events.onClick (Drill ("in:" ++ name) r.name)
                            ]
                            (Html.span [] [ Html.text r.name ]
                                :: (if kindSuffix r.kind == "" then
                                        []

                                    else
                                        suffixHtml (kindSuffix r.kind)
                                   )
                            )
                            :: (if r.via /= name then
                                    [ Html.span [ Html.Attributes.style "flex" "none", Html.Attributes.style "font-size" "12px", Html.Attributes.style "color" (cssColor grey) ]
                                        [ Html.text "from "
                                        , Html.span
                                            [ Html.Attributes.style "cursor" "pointer"
                                            , Html.Attributes.style "color" (cssColor linkBlue)
                                            , Html.Events.onClick (Drill ("in:" ++ name) r.via)
                                            ]
                                            [ Html.text r.via ]
                                        ]
                                    ]

                                else
                                    []
                               )
                        )
                    )
                )

        columns =
            [ RuledColumn (fillPortion 4) "Name" nameCell
            , RuledColumn (fillPortion 3) "Value" (memberValue name)
            , RuledColumn (fillPortion 5) "Description" (\r -> oneLine [ Font.color grey ] (firstLineWhole r.description))
            ]
                ++ (if ctx.editing then
                        [ RuledColumn (px 110)
                            ""
                            (\r ->
                                if r.via == name then
                                    referenceAction header r

                                else
                                    none
                            )
                        ]

                    else
                        []
                   )
    in
    -- the header stays; the rows scroll under it, so the table fits the window
    column [ width fill, htmlAttribute (Html.Attributes.style "flex" "0 1 auto"), minHeightZero ]
        [ ruledHeader columns
        , column
            [ width fill
            , spacing 8
            , paddingEach { top = 0, bottom = 12, left = 0, right = 0 }
            , htmlAttribute (Html.Attributes.id "members-rows")
            , htmlAttribute (Html.Attributes.style "overflow-y" "auto")
            , htmlAttribute (Html.Attributes.style "flex" "0 1 auto")
            , minHeightZero
            ]
            (if List.isEmpty ordered then
                [ addMember ]

             else
                [ ruledRows columns ordered, addMember ]
            )
        ]


{-| Elements, then objects, then arrays: how members are ordered wherever they are listed -}
kindOrder : String -> Int
kindOrder kind =
    case kind of
        "element" ->
            0

        "object" ->
            1

        "array" ->
            2

        _ ->
            3


{-| A member's value on one line: an element's in ink; the kind words of the others in grey,
with the names of an array's items in ink, opening the item as the member's name opens the
member, so what is ink can be read or followed and what is grey only says the kind -}
memberValue : String -> T.Reference -> Element Msg
memberValue name r =
    if List.isEmpty r.items then
        oneLine
            (if r.kind == "element" then
                []

             else
                [ Font.color grey ]
            )
            r.value

    else
        let
            prefix =
                String.dropRight (String.length (String.join ", " r.items)) r.value

            item i =
                Html.span
                    [ Html.Attributes.class "member-ref"
                    , Html.Attributes.style "cursor" "pointer"
                    , Html.Attributes.style "color" (cssColor ink)
                    , Html.Events.onClick (Drill ("in:" ++ name) i)
                    ]
                    [ Html.text i ]
        in
        el [ width fill, htmlAttribute (Html.Attributes.style "min-width" "0"), htmlAttribute (Html.Attributes.title r.value) ]
            (html
                (Html.div
                    [ Html.Attributes.style "white-space" "nowrap"
                    , Html.Attributes.style "overflow" "hidden"
                    , Html.Attributes.style "line-height" "1.4"
                    , Html.Attributes.style "text-overflow" "ellipsis"
                    , Html.Attributes.style "color" (cssColor grey)
                    ]
                    (Html.text prefix :: List.intersperse (Html.text ", ") (List.map item r.items))
                )
            )


{-| An item type's own enumeration constants of one field, editable in place. When something in its
lineage already enumerates the field, new constants come from the narrowest inherited set,
with their titles and descriptions; only then are they compatible. Otherwise any value of
the field's type can be entered. -}
enumerationEditor : Context -> String -> String -> String -> Element Msg
enumerationEditor ctx name field jsonType =
    let
        own =
            List.filter (\o -> o.source == name && o.field == field) ctx.page.enumConsts

        inherited =
            ctx.page.enumConsts
                |> List.filter (\o -> o.source /= name && o.field == field)
                |> T.effectiveEnumerations
                |> List.head
                |> Maybe.map Tuple.second

        ownConsts =
            List.map .const own
    in
    column [ width fill, spacing 12 ]
        [ -- under the primitive's heading and its Format, the table needs no title
          if List.isEmpty own then
            el [ Font.color grey, Font.size 12 ] (text "No constants of its own yet.")

          else
            ruledTable
                [ RuledColumn (px (codeWidth own)) "Constant" (\o -> mono (T.showConst o.const))
                , RuledColumn (fillPortion 2) "Title" (\o -> cellField ctx "Title" (FEnumConstTitle field o.const))
                , RuledColumn (fillPortion 3) "Description" (\o -> cellField ctx "Description" (FEnumConstDescription field o.const))
                , RuledColumn (fillPortion 2) "Validation" (enumConstConstraints name field (constrainable ctx field))
                , RuledColumn (px 70) "" (\o -> rowAction red (ApplyEdit (Edit.RemoveEnumConst name field (constValue o.const))) "Remove")
                ]
                own
        , case ctx.page.constraintForm of
            Just form ->
                if form.field == field && List.member form.const ownConsts then
                    constraintFormView ctx form

                else
                    none

            Nothing ->
                none
        , case inherited of
            Just values ->
                let
                    source =
                        List.head values |> Maybe.map .source |> Maybe.withDefault ""

                    candidates =
                        List.filter (\o -> not (List.member o.const ownConsts)) values
                in
                column [ spacing 6, width fill ]
                    [ el [ Font.color grey, Font.size 12 ] (text ("Add from " ++ source ++ ", the narrowest enumeration it inherits:"))
                    , wrappedRow [ spacing 6 ]
                        (List.map
                            (\o ->
                                button [ Font.size 12, paddingXY 6 4 ]
                                    (ApplyEdit (Edit.UpsertEnumConst name { field = field, const = constValue o.const, title = o.title, description = o.description }))
                                    ("+ " ++ T.showConst o.const)
                            )
                            candidates
                        )
                    ]

            Nothing ->
                row [ spacing 8, width fill ]
                    [ el [ width (fillPortion 1) ] (textField ctx False ("New " ++ field) (FNewConst field))
                    , el [ width (fillPortion 2) ] (textField ctx False "Title" (FNewTitle field))
                    , el [ width (fillPortion 3) ] (textField ctx False "Description" (FNewDescription field))
                    , el [ alignBottom ] (button [] (AddFreeEnumConst field jsonType) "Add")
                    ]
        ]


{-| The primitives an enumeration constant of field may constrain: the item type's others that have no
format or pattern in the lineage, since the rules let only those take one per constant -}
constrainable : Context -> String -> List String
constrainable ctx field =
    T.primitives ctx.page.primitives
        |> List.map Tuple.first
        |> List.filter (\p -> p.prop /= field && p.format == Nothing && p.pattern == Nothing && p.jsonType == "string")
        |> List.map .prop


enumConstConstraints : String -> String -> List String -> T.EnumConst -> Element Msg
enumConstConstraints name field candidates o =
    let
        constrained =
            List.map .prop o.constraints

        free =
            List.filter (\p -> not (List.member p constrained)) candidates
    in
    column [ width fill, spacing 4, centerY, Font.size 12 ]
        (List.map
            (\c ->
                -- a long pattern is cut to the line, whole on hover
                row [ width fill, spacing 6 ]
                    [ monoLine (T.showConstraints [ c ])
                    , actionLink red (ApplyEdit (Edit.RemoveEnumConstProp name field (constValue o.const) c.prop)) "Remove"
                    ]
            )
            o.constraints
            ++ (case free of
                    first :: _ ->
                        [ actionLink linkBlue (OpenConstraint field o.const first) "+ Validation" ]

                    [] ->
                        []
               )
        )


constraintFormView : Context -> ConstraintForm -> Element Msg
constraintFormView ctx form =
    let
        constrained =
            ctx.page.enumConsts
                |> List.filter (\o -> o.field == form.field && o.const == form.const)
                |> List.concatMap (.constraints >> List.map .prop)

        candidates =
            constrainable ctx form.field |> List.filter (\p -> not (List.member p constrained))
    in
    column [ width fill, spacing 12, padding 12, Border.width 1, Border.color line, Border.rounded 6, htmlAttribute (Html.Attributes.attribute "aria-label" "New validation") ]
        [ paragraph [ Font.size 14 ] [ text ("When " ++ form.field ++ " is " ++ T.showConst form.const ++ ", require") ]
        , smallRadio "Primitive" form.prop (List.map (\p -> ( p, p )) candidates) (\p -> ConstraintFormChanged { form | prop = p })
        , smallRadio "Validation" (Maybe.withDefault "" form.format) formatChoices (\f -> ConstraintFormChanged { form | format = nonEmpty f })
        , if form.format == Nothing then
            Input.text [ paddingXY 8 6, Font.family [ Font.monospace ], onKey "Enter" SubmitConstraint ]
                { onChange = \t -> ConstraintFormChanged { form | pattern = t }
                , text = form.pattern
                , placeholder = Nothing
                , label = Input.labelAbove [ Font.color grey, Font.size 12 ] (text "Pattern")
                }

          else
            none
        , dialogError form.error
        , row [ spacing 8 ] [ button [] CancelConstraint "Cancel", primaryButton SubmitConstraint "Add validation" ]
        ]


formatChoices : List ( String, String )
formatChoices =
    [ ( "", "pattern" ), ( "date", "date" ), ( "date-time", "date-time" ) ]


nonEmpty : String -> Maybe String
nonEmpty t =
    if t == "" then
        Nothing

    else
        Just t


smallRadio : String -> String -> List ( String, String ) -> (String -> Msg) -> Element Msg
smallRadio label selected choices onChange =
    smallRadioWith label selected choices (\_ -> False) onChange


{-| A radio row whose unavailable choices are greyed out: they stay to say what there is -}
smallRadioWith : String -> String -> List ( String, String ) -> (String -> Bool) -> (String -> Msg) -> Element Msg
smallRadioWith label selected choices disabled onChange =
    let
        dot off state =
            el
                [ width (px 13)
                , height (px 13)
                , Border.rounded 6
                , Border.width
                    (if state == Input.Selected then
                        4

                     else
                        1
                    )
                , Border.color
                    (if off then
                        faint

                     else if state == Input.Selected then
                        linkBlue

                     else
                        grey
                    )
                , Background.color white
                ]
                none

        option ( v, l ) =
            let
                off =
                    disabled v
            in
            Input.optionWith v
                (\state ->
                    row
                        ([ spacing 6 ]
                            ++ (if off then
                                    [ Font.color faint, htmlAttribute (Html.Attributes.style "cursor" "not-allowed") ]

                                else
                                    []
                               )
                        )
                        [ dot off state, text l ]
                )
    in
    Input.radioRow [ spacing 16, Font.size 12 ]
        { onChange = onChange
        , selected = Just selected
        , label = Input.labelLeft [ Font.color grey, Font.size 12, paddingEach { top = 0, right = 12, bottom = 0, left = 0 }, width (px 70) ] (text label)
        , options = List.map option choices
        }


smallCheck : String -> Bool -> (Bool -> Msg) -> Element Msg
smallCheck label checked onChange =
    Input.checkbox [ Font.size 12 ]
        { onChange = onChange, icon = Input.defaultCheckbox, checked = checked, label = Input.labelRight [] (text label) }


primitiveProps : List String
primitiveProps =
    [ "Value", "Unit", "Decimals", "Precision", "StartTime", "EndTime" ]


{-| A new declaration: what the lineage already declares, or the usual shape of the prop -}
newPrimitive : Context -> String -> T.Primitive
newPrimitive ctx prop =
    case T.primitives ctx.page.primitives |> List.map Tuple.first |> List.filter (\p -> p.prop == prop) |> List.head of
        Just p ->
            p

        Nothing ->
            usualPrimitive prop


{-| The usual shape of a primitive nothing in the lineage declares -}
usualPrimitive : String -> T.Primitive
usualPrimitive prop =
    { source = ""
    , prop = prop
    , jsonType =
        if prop == "Decimals" || prop == "Precision" then
            "integer"

        else
            "string"
    , isArray = False
    , format =
        if prop == "StartTime" || prop == "EndTime" then
            Just "date-time"

        else
            Nothing
    , pattern = Nothing
    , required = prop == "Value"
    , uniqueItems = False
    }


{-| An item type's own primitives, editable in place, each with its enumeration constants under it when its
format is enumeration; what it inherits shows in the table above and is edited on the item type it
comes from. An inherited Value or Unit is listed too, saying it is declared here before it is
given an enumeration here or its enumeration is narrowed. -}
primitiveEditor : Context -> String -> Element Msg
primitiveEditor ctx name =
    let
        own =
            List.filter (\p -> p.source == name) ctx.page.primitives

        missing =
            List.filter (\prop -> not (List.member prop (List.map .prop own))) primitiveProps

        inheritedEnumerable =
            T.primitives ctx.page.primitives
                |> List.map Tuple.first
                |> List.filter (\p -> enumerable p.prop && not (List.member p.prop (List.map .prop own)))

        heading p note =
            row [ width fill, spacing 12 ]
                [ el [ Font.semiBold ] (text p.prop)
                , note
                ]

        others p =
            List.filter (\d -> d.prop == p.prop && d.source /= name) ctx.page.primitives

        names ds =
            List.intersperse (text " and ") (List.map (\d -> schemaLink ("in:" ++ name) d.source) ds)

        primRow p =
            let
                set q =
                    SetPrimitive (toProperty q)

                requiredElsewhere =
                    List.filter .required (others p)
            in
            column [ width fill, spacing 8, paddingXY 0 12, Border.widthEach { top = 1, right = 0, bottom = 0, left = 0 }, Border.color line ]
                [ heading p
                    (row [ width fill, spacing 4 ]
                        [ if List.isEmpty (others p) then
                            none

                          else
                            row [ Font.color grey, Font.size 12, spacing 4 ] (text "also declared by" :: names (others p))
                        , el [ alignRight ] (actionLink red (ApplyEdit (Edit.RemoveItemTypeProperty name p.prop)) ("Remove " ++ p.prop))
                        ]
                    )
                , smallRadio "Type"
                    p.jsonType
                    (List.map (\t -> ( t, t )) [ "string", "number", "integer", "boolean" ])
                    (\t ->
                        if t == "string" then
                            set { p | jsonType = t }

                        else
                            set { p | jsonType = t, format = Nothing, pattern = Nothing }
                    )
                , row [ spacing 16 ]
                    [ el [ width (px 70) ] none
                    , smallCheck "Array" p.isArray (\b -> set { p | isArray = b, uniqueItems = b && p.uniqueItems })
                    , if p.isArray then
                        smallCheck "Unique items" p.uniqueItems (\b -> set { p | uniqueItems = b })

                      else
                        none
                    , smallCheck "Required" p.required (\b -> set { p | required = b })
                    , if p.required || List.isEmpty requiredElsewhere then
                        none

                      else
                        row [ Font.color grey, Font.size 12, spacing 4 ] (text "required anyway by" :: names requiredElsewhere)
                    ]
                , formatEditor ctx name p
                ]

        inheritedRow p =
            column [ width fill, spacing 8, paddingXY 0 12, Border.widthEach { top = 1, right = 0, bottom = 0, left = 0 }, Border.color line ]
                [ heading p (row [ Font.color grey, Font.size 12, spacing 4 ] [ text "from", schemaLink ("in:" ++ name) p.source ])
                , el [ Font.color grey, Font.size 12 ]
                    (text
                        ("Declare "
                            ++ p.prop
                            ++ (if hasEnumeration ctx p.prop then
                                    " here to narrow its enumeration."

                                else
                                    " here to give it an enumeration."
                               )
                        )
                    )
                ]
    in
    column [ width fill, spacing 6 ]
        [ countedHeading "Own primitives" (List.length own)
        , if List.isEmpty own then
            el [ Font.color grey, Font.size 12 ] (text "None of its own; everything above comes from the item types it composes.")

          else
            column [ width fill ] (List.map primRow own)
        , if List.isEmpty missing then
            none

          else
            wrappedRow [ spacing 6, paddingXY 0 4 ]
                (el [ Font.color grey, Font.size 12 ] (text "Declare:")
                    :: List.map
                        (\prop -> button [ Font.size 12, paddingXY 6 4 ] (SetPrimitive (toProperty (newPrimitive ctx prop))) ("+ " ++ prop))
                        missing
                )
        , column [ width fill ] (List.map inheritedRow inheritedEnumerable)
        ]


{-| Whether a primitive with no enumeration constant, format or pattern shows the enumeration format: as chosen
while the item type is open, else for a Unit, since units are almost always a set -}
enumerationByDefault : String -> Context -> Bool
enumerationByDefault prop ctx =
    Dict.get prop ctx.page.enumerationChosen |> Maybe.withDefault (prop == "Unit")


{-| Value and Unit may be enumerated -}
enumerable : String -> Bool
enumerable prop =
    prop == "Value" || prop == "Unit"


hasEnumeration : Context -> String -> Bool
hasEnumeration ctx prop =
    List.any (\o -> o.field == prop) ctx.page.enumConsts


{-| How a primitive's values are limited: a pattern (empty for none), a date or date-time
format, or an enumeration, which is offered as a format too. Enumeration constants, once there are any,
fix the choice until they are removed. -}
formatEditor : Context -> String -> T.Primitive -> Element Msg
formatEditor ctx name p =
    let
        enumConsts =
            List.filter (\o -> o.field == p.prop) ctx.page.enumConsts

        ownEnumConsts =
            List.filter (\o -> o.source == name) enumConsts

        isString =
            p.jsonType == "string"

        selected =
            case p.format of
                Just f ->
                    f

                Nothing ->
                    if enumerable p.prop && (not (List.isEmpty enumConsts) || (p.pattern == Nothing && enumerationByDefault p.prop ctx)) then
                        "enumeration"

                    else
                        "pattern"

        choices =
            (if isString then
                [ ( "pattern", "pattern" ), ( "date", "date" ), ( "date-time", "date-time" ) ]

             else
                [ ( "pattern", "any" ) ]
            )
                ++ (if enumerable p.prop then
                        [ ( "enumeration", "enumeration" ) ]

                    else
                        []
                   )

        choose f =
            if not (List.isEmpty enumConsts) && f /= "enumeration" then
                -- enumeration constants fix the format until they are removed
                ChooseFormat p.prop True Nothing

            else
                case f of
                    "enumeration" ->
                        ChooseFormat p.prop
                            True
                            (if p.format /= Nothing || p.pattern /= Nothing then
                                Just (toProperty { p | format = Nothing, pattern = Nothing })

                             else
                                Nothing
                            )

                    "pattern" ->
                        ChooseFormat p.prop
                            False
                            (if p.format /= Nothing then
                                Just (toProperty { p | format = Nothing })

                             else
                                Nothing
                            )

                    _ ->
                        ChooseFormat p.prop False (Just (toProperty { p | format = Just f, pattern = Nothing }))
    in
    if List.length choices <= 1 then
        none

    else
        column [ width fill, spacing 8 ]
            [ -- enumeration constants fix the format until they are removed
              smallRadioWith "Validation" selected choices (\f -> f /= "enumeration" && not (List.isEmpty enumConsts)) choose
            , if selected == "pattern" && isString then
                el [ width (fill |> maximum 480) ] (textField ctx False ("Pattern of " ++ p.prop ++ " (empty for none)") (FPattern p.prop))

              else
                none
            , if selected == "enumeration" then
                column [ width fill, spacing 6 ]
                    [ if not (List.isEmpty ownEnumConsts) then
                        el [ Font.color grey, Font.size 12 ] (text "Remove its constants to choose another validation.")

                      else if not (List.isEmpty enumConsts) then
                        el [ Font.color grey, Font.size 12 ] (text "Its enumeration comes from the item types it composes, so the validation stays enumeration.")

                      else
                        none
                    , enumerationEditor ctx name p.prop p.jsonType
                    ]

              else
                none
            ]


dialogView : Model -> Element Msg
dialogView model =
    case model.dialog of
        Nothing ->
            none

        Just dialog ->
            let
                -- the tab it is about
                tab =
                    dialogDb dialog |> Maybe.andThen (\db -> Dict.get db model.tabs)
            in
            el [ width fill, height fill, Background.color scrim ]
                (column
                    [ centerX
                    , centerY
                    , width (px 560)
                    , Background.color white
                    , padding 24
                    , spacing 16
                    , Border.rounded 6
                    , onKey "Escape" CloseDialog
                    , htmlAttribute (Html.Attributes.attribute "role" "dialog")
                    , htmlAttribute (Html.Attributes.attribute "aria-modal" "true")
                    ]
                    (dialogBody model.gitHub tab dialog)
                )


usersSummary : String -> Maybe (List T.User) -> String -> Element Msg
usersSummary name users consequence =
    case users of
        Nothing ->
            el [ Font.color grey ] (text ("Finding the schemas that use " ++ name ++ "…"))

        Just [] ->
            el [ Font.color grey ] (text ("No schema uses " ++ name ++ "."))

        Just us ->
            column [ spacing 6, width fill ]
                [ paragraph []
                    [ text
                        (String.fromInt (List.length us)
                            ++ (if List.length us == 1 then
                                    " schema uses "

                                else
                                    " schemas use "
                               )
                            ++ name
                            ++ "; "
                            ++ consequence
                        )
                    ]
                , column [ spacing 4, height (shrink |> maximum 220), scrollbarY, width fill ]
                    (List.map (\u -> row [ spacing 8 ] [ text u.name, el [ Font.color grey, Font.size 12 ] (text (relationLabel u.relation)), kindTag u.kind ]) us)
                ]


dialogError : Maybe String -> Element Msg
dialogError err =
    case err of
        Just e ->
            paragraph [ Font.color red ] [ text e ]

        Nothing ->
            none


primaryButton : Msg -> String -> Element Msg
primaryButton =
    button [ Background.color ink, Font.color white, Border.color ink, mouseOver [ Background.color inkSoft ] ]


{-| Closes a form sent to GitHub: Cancel, until it is sent. Then closing does not stop it. -}
closeButton : Progress -> Element Msg
closeButton progress =
    button []
        CloseDialog
        (if progress == Sending then
            "Close"

         else
            "Cancel"
        )


refusal : Progress -> Maybe String
refusal progress =
    case progress of
        Refused why ->
            Just why

        _ ->
            Nothing


dialogBody : GitHubInfo -> Maybe Tab -> Dialog -> List (Element Msg)
dialogBody gitHub tab dialog =
    let
        ws =
            Maybe.andThen workspaceOf tab
    in
    case dialog of
        RenameDialog d ->
            [ el [ Font.size 16, Font.semiBold ] (text ("Rename " ++ d.name))
            , Input.text [ paddingXY 8 6, htmlAttribute (Html.Attributes.autofocus True), onKey "Enter" ConfirmDialog ]
                { onChange = DialogText, text = d.text, placeholder = Nothing, label = Input.labelAbove [ Font.color grey, Font.size 12 ] (text "New name") }
            , usersSummary d.name d.users "they will refer to the new name."
            , if d.kind == "item_type" then
                none

              else
                paragraph [ Font.size 12, Font.color amber ]
                    [ text "Property names equal schema names, so every document that uses this one as a key must change too: a breaking change." ]
            , dialogError d.error
            , row [ spacing 8, alignRight ] [ button [] CloseDialog "Cancel", primaryButton ConfirmDialog "Rename" ]
            ]

        DeleteDialog d ->
            [ el [ Font.size 16, Font.semiBold ] (text ("Delete " ++ d.name ++ "?"))
            , usersSummary d.name d.users "their references to it are removed too."
            , paragraph [ Font.color grey, Font.size 12 ] [ text "Undo brings it back with its references." ]
            , dialogError d.error
            , row [ spacing 8, alignRight ] [ button [] CloseDialog "Cancel", button [ Background.color red, Font.color white, Border.color red ] ConfirmDialog "Delete" ]
            ]

        SignInDialog d ->
            [ el [ Font.size 16, Font.semiBold ] (text "Sign in to GitHub")
            , paragraph []
                [ text "Paste a personal access token. The editor keeps it in this browser tab's memory only: it is gone when the page reloads or you sign out." ]
            , paragraph [ Font.color grey, Font.size 12 ]
                [ text ("A fine-grained token needs access to " ++ gitHub.taxonomyRepo ++ ", or to your fork of it, with Contents and Pull requests set to Read and write. A classic token needs the public_repo scope. ")
                , newTabLink [ Font.color linkBlue ] { url = "https://github.com/settings/personal-access-tokens/new", label = text "Create a token on GitHub" }
                ]
            , Input.currentPassword [ paddingXY 8 6, htmlAttribute (Html.Attributes.autofocus True), htmlAttribute (Html.Attributes.id "github-token"), onKey "Enter" SignIn ]
                { onChange = SetToken, text = d.token, placeholder = Just (Input.placeholder [] (text "github_pat_…")), label = Input.labelAbove [ Font.color grey, Font.size 12 ] (text "Token"), show = False }
            , dialogError (refusal d.progress)
            , row [ spacing 8, alignRight ]
                [ closeButton d.progress
                , if d.progress == Sending then
                    el [ paddingXY 12 6, Font.color grey ] (text "Checking…")

                  else
                    primaryButton SignIn "Sign in"
                ]
            ]

        SavedDialog saved ->
            [ el [ Font.size 16, Font.semiBold ] (text "Saved to GitHub")
            , paragraph []
                [ text "Committed to "
                , newTabLink [ Font.color linkBlue, htmlAttribute (Html.Attributes.id "saved-branch-link") ] { url = saved.url, label = text saved.branch }
                , text (" in " ++ saved.repo ++ ".")
                , case Maybe.andThen (.saved >> .pull) ws of
                    Just pr ->
                        text (" Pull request #" ++ String.fromInt pr.number ++ " has the commit.")

                    Nothing ->
                        text " No pull request is open for it yet."
                ]
            , if saved.theirs > 0 then
                paragraph [ htmlAttribute (Html.Attributes.id "saved-theirs") ]
                    [ text
                        ("Your changes were made on the taxonomy's default branch as it is now, which had "
                            ++ (if saved.theirs == 1 then
                                    "one newer change. It is"

                                else
                                    thousands saved.theirs ++ " newer changes. They are"
                               )
                            ++ " in this workspace now too."
                        )
                    ]

              else
                none
            , row [ spacing 8, alignRight ]
                (case Maybe.andThen (.saved >> .pull) ws of
                    Just _ ->
                        [ primaryButton CloseDialog "Done" ]

                    Nothing ->
                        [ button [] CloseDialog "Done", primaryButton (OpenPullDialog saved.message) "Open a pull request…" ]
                )
            ]

        SaveDialog d ->
            let
                onto =
                    Maybe.andThen (.saved >> commitsOnto gitHub) ws

                newBranchField =
                    Input.text [ paddingXY 8 6, htmlAttribute (Html.Attributes.id "save-branch") ]
                        { onChange = SetSaveBranch, text = d.branch, placeholder = Nothing, label = Input.labelAbove [ Font.color grey, Font.size 12 ] (text "New branch") }
            in
            [ el [ Font.size 16, Font.semiBold ] (text "Save to GitHub")
            , paragraph []
                [ text
                    ("The workspace is committed as Master-OB-OpenAPI.yaml"
                        ++ (if d.onto && onto /= Nothing then
                                "."

                            else
                                (", on a new branch in " ++ gitHub.taxonomyRepo ++ " if you can write to it, or else in your fork.")
                           )
                        ++ (if Maybe.andThen (.saved >> .pull) ws /= Nothing then
                                ""

                            else
                                " No pull request is opened; that is a step of its own."
                           )
                    )
                ]
            , case Maybe.map .source tab of
                Just (Local _) ->
                    paragraph [ Font.color amber, htmlAttribute (Html.Attributes.id "save-whole") ]
                        [ text "This file came from your computer, so the editor cannot tell what is new in it. The branch will hold exactly this file: anything on the default branch that it lacks is removed. Compare it with the default branch first to see the difference." ]

                _ ->
                    none
            , case onto of
                Just b ->
                    Input.radio [ spacing 8, htmlAttribute (Html.Attributes.id "save-onto") ]
                        { onChange = SetSaveOnto
                        , selected = Just d.onto
                        , label = Input.labelHidden "Where to commit"
                        , options =
                            [ Input.option True (text ("Commit to " ++ b.branch ++ " in " ++ b.repo))
                            , Input.option False (text "Commit to a new branch")
                            ]
                        }

                Nothing ->
                    none
            , if d.onto && onto /= Nothing then
                none

              else
                newBranchField
            , Input.text [ paddingXY 8 6, htmlAttribute (Html.Attributes.id "save-message"), onKey "Enter" SaveToGitHub ]
                { onChange = SetSaveMessage, text = d.message, placeholder = Nothing, label = Input.labelAbove [ Font.color grey, Font.size 12 ] (text "Commit message") }
            , dialogError (refusal d.progress)
            , row [ spacing 8, alignRight ]
                [ closeButton d.progress
                , if d.progress == Sending then
                    el [ paddingXY 12 6, Font.color grey ] (text "Saving…")

                  else
                    primaryButton SaveToGitHub "Save"
                ]
            ]

        PullDialog d ->
            let
                b =
                    Maybe.andThen (.saved >> .branch) ws
            in
            [ el [ Font.size 16, Font.semiBold ] (text "Open a pull request")
            , paragraph []
                [ text
                    ("A pull request from "
                        ++ (Maybe.map (\x -> x.branch ++ " in " ++ x.repo) b |> Maybe.withDefault "this branch")
                        ++ " into "
                        ++ gitHub.taxonomyRepo
                        ++ "'s default branch. Its description is the change log since the branch left it. Later saves to the branch become part of it."
                    )
                ]
            , Input.text [ paddingXY 8 6, htmlAttribute (Html.Attributes.id "pull-title"), htmlAttribute (Html.Attributes.autofocus True), onKey "Enter" CreatePull ]
                { onChange = SetPullTitle, text = d.title, placeholder = Nothing, label = Input.labelAbove [ Font.color grey, Font.size 12 ] (text "Title") }
            , dialogError (refusal d.progress)
            , row [ spacing 8, alignRight ]
                [ closeButton d.progress
                , if d.progress == Sending then
                    el [ paddingXY 12 6, Font.color grey ] (text "Opening…")

                  else
                    primaryButton CreatePull "Open pull request"
                ]
            ]

        ReviewDialog d ->
            let
                approve =
                    d.event == "APPROVE"
            in
            [ el [ Font.size 16, Font.semiBold ] (text (if approve then "Approve" else "Request changes"))
            , Input.multiline [ height (px 120), htmlAttribute (Html.Attributes.id "review-body"), htmlAttribute (Html.Attributes.autofocus True) ]
                { onChange = SetReviewBody
                , text = d.body
                , placeholder = Nothing
                , label = Input.labelAbove [ Font.color grey, Font.size 12 ] (text (if approve then "Comment (optional)" else "What should change"))
                , spellcheck = True
                }
            , dialogError (refusal d.progress)
            , row [ spacing 8, alignRight ]
                [ closeButton d.progress
                , if d.progress == Sending then
                    el [ paddingXY 12 6, Font.color grey ] (text "Sending…")

                  else
                    primaryButton SubmitReview (if approve then "Approve" else "Request changes")
                ]
            ]

        MergeDialog d ->
            case Maybe.andThen (.saved >> .pull) ws of
                Just pr ->
                    [ el [ Font.size 16, Font.semiBold ] (text ("Merge pull request #" ++ String.fromInt pr.number ++ "?"))
                    , paragraph []
                        [ text
                            ("It merges "
                                ++ (Maybe.andThen (.saved >> .origin) ws |> Maybe.map (\o -> String.left 7 o.commit) |> Maybe.withDefault "the head")
                                ++ ", the commit open here, into "
                                ++ pr.baseRef
                                ++ ". If the branch has moved on since, GitHub refuses."
                                ++ (if Maybe.map (.changes >> .unsaved) ws |> Maybe.withDefault 0 |> (<) 0 then
                                        " Changes not saved here are not part of it."

                                    else
                                        ""
                                   )
                            )
                        ]
                    , dialogError (refusal d.progress)
                    , row [ spacing 8, alignRight ]
                        [ closeButton d.progress
                        , if d.progress == Sending then
                            el [ paddingXY 12 6, Font.color grey ] (text "Merging…")

                          else
                            primaryButton MergePull "Merge"
                        ]
                    ]

                Nothing ->
                    [ button [] CloseDialog "Close" ]

        CloseWorkspaceDialog d ->
            [ el [ Font.size 16, Font.semiBold ] (text ("Close " ++ d.title ++ "?"))
            , paragraph []
                [ text
                    ("Its "
                        ++ String.fromInt d.changes
                        ++ (if d.changes == 1 then
                                " change is only in this browser tab, and closing drops it. Export YAML first to keep it."

                            else
                                " changes are only in this browser tab, and closing drops them. Export YAML first to keep them."
                           )
                    )
                ]
            , row [ spacing 8, alignRight ] [ button [] CloseDialog "Cancel", button [ Background.color red, Font.color white, Border.color red ] ConfirmDialog "Close" ]
            ]

        NewDialog d ->
            let
                childLabel =
                    case d.kind of
                        "element" ->
                            Just "Item types: one basic item type (StringItemType, NumberItemType, …), and any others"

                        "item_type" ->
                            Just "Composes"

                        "array" ->
                            Just "Array of"

                        _ ->
                            Nothing
            in
            [ el [ Font.size 16, Font.semiBold ] (text "New schema")
            , Input.radioRow [ spacing 16 ]
                { onChange = NewKind
                , selected = Just d.kind
                , label = Input.labelAbove [ Font.color grey, Font.size 12, paddingXY 0 4 ] (text "Kind")
                , options = List.map (\k -> Input.option k (text (kindLabel k))) [ "element", "object", "array", "item_type" ]
                }
            , Input.text [ paddingXY 8 6, htmlAttribute (Html.Attributes.autofocus True) ]
                { onChange = DialogText, text = d.name, placeholder = Nothing, label = Input.labelAbove [ Font.color grey, Font.size 12 ] (text "Name") }
            , case childLabel of
                Just label ->
                    column [ spacing 8, width fill ]
                        [ if d.kind == "array" then
                            itemsAreChoice (List.length d.children) d.itemsAre NewItemsAre

                          else
                            none
                        , el [ Font.color grey, Font.size 12 ] (text label)
                        , wrappedRow [ spacing 6 ]
                            (List.map
                                (\c -> row [ spacing 4, paddingXY 6 4, Border.rounded 4, Background.color hairline ] [ text c, closeMark ("Remove " ++ c) (NewRemoveChild c) ])
                                d.children
                            )
                        , Input.text [ paddingXY 8 6 ]
                            { onChange = NewQuery, text = d.query, placeholder = Just (Input.placeholder [] (text "Type part of a name")), label = Input.labelHidden "Find" }
                        , column (suggestionBox "new-options" ForNew)
                            (List.map
                                (\( n, k ) ->
                                    row [ width fill, spacing 8, paddingXY 4 4, pointer, mouseOver [ Background.color wash ], Events.onClick (NewAddChild n), kindTitle k ]
                                        [ text n
                                        , mixedKindTag d.suggestions k
                                        , -- the text stays after a pick, so the ones chosen are marked
                                          if List.member n d.children then
                                            el [ alignRight, Font.color grey, Font.size 12 ] (text "✓ chosen")

                                          else
                                            none
                                        ]
                                )
                                d.suggestions
                            )
                        ]

                Nothing ->
                    none
            , if d.kind == "item_type" && List.isEmpty d.children then
                column [ spacing 8, width fill, htmlAttribute (Html.Attributes.id "new-primitive") ]
                    [ el [ Font.color grey, Font.size 12 ] (text "Or its first primitive, when it composes nothing")
                    , Input.radioRow [ spacing 12, Font.size 12 ]
                        { onChange = NewPrimitive
                        , selected = d.primitive
                        , label = Input.labelHidden "First primitive"
                        , options = List.map (\p -> Input.option p (text p)) primitiveProps
                        }
                    ]

              else
                none
            , dialogError d.error
            , row [ spacing 8, alignRight ] [ button [] CloseDialog "Cancel", primaryButton ConfirmDialog "Create" ]
            ]


{-| An element's or item type's value at a glance: its primitives merged over the lineage,
and the enumeration constants in effect -}
valueCard : Context -> T.Header -> Element Msg
valueCard ctx header =
    let
        name =
            header.name

        prims =
            T.primitives ctx.page.primitives

        enumConsts =
            T.effectiveEnumerations ctx.page.enumConsts

    in
    column [ width fill, spacing 32 ]
        [ -- the same line in Edit mode: the editor below has each primitive's own part
          valueSummary header ctx.page.primitives prims enumConsts
        , if ctx.editing && header.kind == "item_type" then
            primitiveEditor ctx name

          else
            column [ width fill, spacing 32 ] (List.map (enumerationTable header) enumConsts)
        ]


{-| The value in one line, a part per primitive: "Value string, required · Unit one of 11
constants". An item type says where a primitive comes from when another item type declares it;
an element's item types are in its header already. -}
valueSummary : T.Header -> List T.Primitive -> List ( T.Primitive, List String ) -> List ( String, List T.EnumConst ) -> Element Msg
valueSummary header declared prims enumConsts =
    let
        links names =
            List.intersperse (el [ Font.color grey ] (text " and ")) (List.map (schemaLink ("in:" ++ header.name)) names)

        part ( p, sources ) =
            let
                enumConstCount =
                    enumConsts |> List.filter (\( f, _ ) -> f == p.prop) |> List.head |> Maybe.map (Tuple.second >> List.length)

                shape =
                    case enumConstCount of
                        Just n ->
                            [ text
                                ((if p.isArray then
                                    "any of "

                                  else
                                    "one of "
                                 )
                                    ++ String.fromInt n
                                    ++ " constants"
                                )
                            ]

                        Nothing ->
                            [ text
                                ((if p.isArray then
                                    "array of "

                                  else
                                    ""
                                 )
                                    ++ Maybe.withDefault p.jsonType p.format
                                )
                            ]
                                ++ (case p.pattern of
                                        Just pat ->
                                            [ text " matching ", el [ Font.family [ Font.monospace ], Font.size 12 ] (text pat) ]

                                        Nothing ->
                                            []
                                   )

                itemType =
                    header.kind == "item_type"

                -- an item type says which item types require it, when it does not itself
                requiredBy =
                    declared |> List.filter (\d -> d.prop == p.prop && d.required) |> List.map .source

                required =
                    if not p.required then
                        []

                    else if itemType && not (List.member header.name requiredBy) then
                        el [ Font.color grey ] (text ", required by ") :: links requiredBy

                    else
                        [ text ", required" ]

                -- and where a primitive it does not declare comes from
                from =
                    if itemType && not (List.member header.name sources) then
                        el [ Font.color grey ] (text " from ") :: links sources

                    else
                        []
            in
            el [ Font.semiBold ] (text p.prop)
                :: text " "
                :: shape
                ++ (if p.uniqueItems then
                        [ text ", unique" ]

                    else
                        []
                   )
                ++ required
                ++ from
    in
    if List.isEmpty prims then
        el [ Font.color grey ] (text "No primitives.")

    else
        paragraph [ Font.size 16, spacing 8 ]
            (prims
                |> List.map part
                |> List.intersperse [ el [ Font.color faint, paddingXY 12 0 ] (text "·") ]
                |> List.concat
            )


{-| An enumeration as a table of one-line rows: code, title, description and what the constant
requires of another primitive. An item type says which item type the set comes from when it
is not its own. -}
enumerationTable : T.Header -> ( String, List T.EnumConst ) -> Element Msg
enumerationTable header ( field, values ) =
    let
        source =
            List.head values |> Maybe.map .source |> Maybe.withDefault ""

        columns =
            [ RuledColumn (px (codeWidth values)) "Constant" (\o -> mono (T.showConst o.const)) ]
                ++ [ RuledColumn (fillPortion 3) "Title" (\o -> oneLine [] o.title) ]
                ++ (if List.any (\o -> o.description /= "") values then
                        [ RuledColumn (fillPortion 5) "Description" (\o -> oneLine [ Font.color grey ] (firstLineWhole o.description)) ]

                    else
                        []
                   )
                ++ (case constrainedProps of
                        [] ->
                            []

                        [ prop ] ->
                            -- one primitive constrained: it names the column, and cells hold only the format or pattern
                            [ RuledColumn (fillPortion 2) prop (\o -> monoLine (List.map constraintText o.constraints |> String.join "; ")) ]

                        _ ->
                            [ RuledColumn (fillPortion 2) "Validation" (\o -> monoLine (T.showConstraints o.constraints)) ]
                   )

        constrainedProps =
            values |> List.concatMap (.constraints >> List.map .prop) |> Set.fromList |> Set.toList

        constraintText c =
            case ( c.format, c.pattern ) of
                ( Just f, _ ) ->
                    "format " ++ f

                ( _, Just pat ) ->
                    "matches " ++ pat

                _ ->
                    ""
    in
    column [ width fill, spacing 12 ]
        [ row [ spacing 8, Font.size 16 ]
            [ el [ Font.semiBold ] (text (field ++ " enumeration"))
            , el [ Font.color grey ] (text (String.fromInt (List.length values)))
            , if header.kind == "item_type" && source /= header.name then
                row [ Font.color grey, Font.size 12, spacing 4 ] [ text "from", schemaLink ("in:" ++ header.name) source ]

              else
                none
            ]
        , ruledTable columns values
        ]


firstLineWhole : String -> String
firstLineWhole s =
    String.lines s |> List.head |> Maybe.withDefault ""


type alias RuledColumn a =
    { width : Length
    , label : String
    , view : a -> Element Msg
    }


{-| A table of rows ruled by hairlines, with no box: the header in small grey over a hairline, then
a row per item. Flex rows rather than elm-ui's table, whose grid tracks do not shrink, so a
cell's one-line text can end in an ellipsis. -}
ruledTable : List (RuledColumn a) -> List a -> Element Msg
ruledTable columns rows =
    column [ width fill ] [ ruledHeader columns, ruledRows columns rows ]


{-| A ruled table's header row, for a table whose rows come apart from it (Members) -}
ruledHeader : List (RuledColumn a) -> Element Msg
ruledHeader columns =
    ruledRow line [ Font.size 12, Font.color grey ] (List.map (\c -> ruledCell c { top = 0, bottom = 6, left = 0, right = 16 } (text c.label)) columns)


{-| A ruled table's rows; each is grey while hovered, as the list's are -}
ruledRows : List (RuledColumn a) -> List a -> Element Msg
ruledRows columns rows =
    column [ width fill, Font.size 14 ]
        (List.map
            (\r ->
                ruledRow hairline
                    [ htmlAttribute (Html.Attributes.class "ruled-row"), mouseOver [ Background.color wash ] ]
                    (List.map (\c -> ruledCell c { top = 5, bottom = 5, left = 0, right = 16 } (c.view r)) columns)
            )
            rows
        )


ruledCell : RuledColumn a -> { top : Int, bottom : Int, left : Int, right : Int } -> Element Msg -> Element Msg
ruledCell c pad content =
    el [ width c.width, centerY, paddingEach pad, htmlAttribute (Html.Attributes.style "min-width" "0") ] content


ruledRow : Color -> List (Attribute Msg) -> List (Element Msg) -> Element Msg
ruledRow color attrs =
    row ([ width fill, Border.widthEach { bottom = 1, top = 0, left = 0, right = 0 }, Border.color color ] ++ attrs)


mono : String -> Element msg
mono s =
    el [ Font.family [ Font.monospace ], Font.size 12 ] (text s)


monoLine : String -> Element msg
monoLine =
    oneLine [ Font.family [ Font.monospace ], Font.size 12 ]


{-| Wide enough for the longest constant, in monospace, and for the Constant header -}
codeWidth : List T.EnumConst -> Int
codeWidth values =
    values |> List.map (.const >> T.showConst >> String.length) |> List.maximum |> Maybe.withDefault 4 |> (\n -> max 72 (min 260 (n * 8 + 16)))


{-| The primitives merged over an item type's lineage, while editing it: what each is, and
the item types that declare it, where an inherited one is edited -}
usedByView : SchemaPage -> Element Msg
usedByView page =
    column [ width fill, spacing 12 ]
        [ row [ spacing 6, Font.size 12 ]
            [ el [ pointer, Font.color linkBlue, mouseOver [ Font.color linkHover ], Events.onClick (Drill ("contains*:" ++ page.name) page.name) ]
                (text ("List every schema that contains " ++ page.name ++ ", at any depth"))
            ]
        , case Dict.get page.name page.usedBy.users of
            Just [] ->
                el [ Font.color grey ] (text "No schema uses this one.")

            _ ->
                usersTree page.usedBy page.name
        ]


usersTree : UsedByState -> String -> Element Msg
usersTree usedBy name =
    case Dict.get name usedBy.users of
        Nothing ->
            el [ Font.color grey ] (text "Loading…")

        Just users ->
            column [ spacing 6 ]
                (List.map
                    (\u ->
                        let
                            open =
                                Set.member u.name usedBy.open
                        in
                        column [ spacing 6 ]
                            [ row [ spacing 8 ]
                                [ el [ pointer, width (px 14), Font.color grey, Events.onClick (ToggleUsers u.name) ]
                                    (disclosure open)
                                , schemaLink ("contains:" ++ name) u.name
                                , el [ Font.color grey, Font.size 12 ] (text (relationLabel u.relation))
                                , kindTag u.kind
                                ]
                            , if open then
                                case Dict.get u.name usedBy.users of
                                    Just [] ->
                                        el [ paddingEach { left = 24, top = 0, right = 0, bottom = 0 }, Font.color grey, Font.size 12 ] (text "used by no other schema")

                                    _ ->
                                        el [ paddingEach { left = 24, top = 0, right = 0, bottom = 0 } ] (usersTree usedBy u.name)

                              else
                                none
                            ]
                    )
                    users
                )



-- Example


exampleView : SchemaPage -> Element Msg
exampleView page =
    let
        example =
            page.example
    in
    column (width fill :: spacing 12 :: restOfHeight)
        [ wrappedRow [ spacing 12 ]
            [ -- where the OpenAPI tab has it
              button [] (Deliver "download") "Download"
            , button [] Shuffle "Regenerate"
            , if Dict.isEmpty example.collapsed then
                none

              else
                -- what it does, not the level it reaches: that is for its tooltip
                button [ htmlAttribute (Html.Attributes.title ("Opens level " ++ String.fromInt (example.depth + 1))) ] OpenLevel "Open one more level"
            ]
        , case ( example.error, example.value ) of
            ( Just err, _ ) ->
                paragraph [ Font.color red ] [ text err ]

            ( Nothing, Just value ) ->
                codeBox "example" (Deliver "copy") "Copy the whole example" <|
                    column [ Font.family [ Font.monospace ], Font.size 12, spacing 2 ]
                        (jsonLines example.collapsed 0 [] Nothing ( page.name, False ) value True)

            ( Nothing, Nothing ) ->
                el [ Font.color grey ] (text "Generating…")
        ]


-- YAML


definitionView : DefinitionState -> Element Msg
definitionView definition =
    column (width fill :: spacing 12 :: restOfHeight)
        [ row [ spacing 12, width fill ]
            [ button [] (DeliverDefinition "download") "Download"

            -- the gist on one line; the rest on hover
            , el
                [ Font.size 12
                , Font.color grey
                , htmlAttribute (Html.Attributes.title "With each element it uses resolved: its item types merged. A comment names an element where its name would be lost, and where a primitive or an enumeration comes from.")
                ]
                (text "As the file writes it, with item types merged")
            ]
        , case ( definition.error, definition.lines ) of
            ( Just err, _ ) ->
                paragraph [ Font.color red ] [ text err ]

            ( Nothing, [] ) ->
                el [ Font.color grey ] (text "Resolving…")

            ( Nothing, lines ) ->
                codeBox "definition" (DeliverDefinition "copy") "Copy the whole definition" <|
                    -- plain HTML: thousands of lines, each wrapping under its own indent
                    html
                        (Html.div
                            [ Html.Attributes.id "definition"
                            , Html.Attributes.style "font-family" "monospace"
                            , Html.Attributes.style "font-size" "12px"
                            , Html.Attributes.style "line-height" "1.45"
                            , Html.Attributes.style "color" (cssColor ink)
                            ]
                            (yamlLines definition.unfolded lines)
                        )
        ]



-- Code boxes


{-| A box like the ones GitHub renders for code blocks: a grey panel as tall as its code, down
to the bottom of the window at most, then scrolling inside itself, with a copy button in its
corner, which stays there while the code scrolls -}
codeBox : String -> Msg -> String -> Element Msg -> Element Msg
codeBox id copy copyTitle content =
    el
        [ width fill
        , Background.color wash
        , Border.rounded 6
        , Border.width 1
        , Border.color lineStrong
        , inFront (el [ alignRight, alignTop, padding 8 ] (copyButton copy copyTitle))
        , htmlAttribute (Html.Attributes.style "flex" "0 1 auto")
        , minHeightZero
        ]
        (el
            [ width fill
            , paddingEach { top = 16, bottom = 16, left = 16, right = 48 }
            , htmlAttribute (Html.Attributes.id (id ++ "-box"))
            , htmlAttribute (Html.Attributes.style "overflow" "auto")
            , htmlAttribute (Html.Attributes.style "flex" "0 1 auto")
            , minHeightZero
            ]
            content
        )


copyButton : Msg -> String -> Element Msg
copyButton msg title =
    Input.button
        [ width (px 30)
        , height (px 30)
        , Border.rounded 6
        , Border.width 1
        , Border.color lineStrong
        , Background.color wash
        , mouseOver [ Background.color hairline ]
        , htmlAttribute (Html.Attributes.title title)
        , htmlAttribute (Html.Attributes.attribute "aria-label" "Copy")
        ]
        { onPress = Just msg, label = el [ centerX, centerY ] copyIcon }


{-| Two overlapping pages, drawn with borders -}
copyIcon : Element msg
copyIcon =
    let
        page =
            el [ width (px 9), height (px 10), Border.width 1, Border.rounded 2, Border.color grey ] none
    in
    el
        [ width (px 14)
        , height (px 15)
        , inFront page
        , inFront (el [ moveRight 4, moveDown 4, Background.color wash, Border.rounded 2 ] page)
        ]
        none



cssColor : Color -> String
cssColor c =
    let
        rgba =
            toRgb c

        channel x =
            String.fromInt (round (x * 255))
    in
    "rgb(" ++ channel rgba.red ++ ", " ++ channel rgba.green ++ ", " ++ channel rgba.blue ++ ")"


openApiKeywords : List String
openApiKeywords =
    [ "$ref", "type", "description", "deprecated", "properties", "items", "required", "oneOf", "anyOf", "allOf", "const", "title", "format", "pattern", "uniqueItems", "x-ob-usage-tips" ]


{-| The YAML lines, highlighted. A block scalar's lines (deeper than the key whose value
ends in | or >) are all string. -}
yamlLines : Set Int -> List DefinitionLine -> List (Html.Html Msg)
yamlLines unfolded lines =
    let
        step { code, comment, link } ( block, acc ) =
            let
                body =
                    String.trimLeft code

                indent =
                    String.length code - String.length body

                inBlock =
                    case block of
                        Just i ->
                            indent > i || body == ""

                        Nothing ->
                            False

                opensBlock =
                    List.any (\h -> String.endsWith (": " ++ h) body || String.endsWith ("- " ++ h) body) [ "|", "|-", "|+", ">", ">-", ">+" ]
            in
            ( if inBlock then
                block

              else if opensBlock then
                Just indent

              else
                Nothing
            , foldable (List.length acc)
                body
                (yamlLine indent
                    (if inBlock then
                        [ span stringColor body ]

                     else
                        yamlTokens link body
                    )
                    comment
                )
                :: acc
            )

        -- a description longer than a line is folded to one, with an ellipsis; a click
        -- opens it, and another folds it again
        foldable i body lineOf =
            if String.startsWith "description: " body && String.length body > 100 then
                let
                    open =
                        Set.member i unfolded
                in
                lineOf
                    ([ Html.Attributes.style "cursor" "pointer"
                     , Html.Attributes.title
                        (if open then
                            "Fold"

                         else
                            "Show all"
                        )
                     , Html.Events.onClick (ToggleFold i)
                     ]
                        ++ (if open then
                                []

                            else
                                [ Html.Attributes.style "display" "-webkit-box"
                                , Html.Attributes.style "-webkit-line-clamp" "1"
                                , Html.Attributes.style "-webkit-box-orient" "vertical"
                                , Html.Attributes.style "overflow" "hidden"
                                ]
                           )
                    )

            else
                lineOf []
    in
    List.foldl step ( Nothing, [] ) lines |> Tuple.second |> List.reverse


span : Color -> String -> Html.Html msg
span color s =
    Html.span [ Html.Attributes.style "color" (cssColor color) ] [ Html.text s ]


{-| One line: its indent becomes a hanging indent, so a long description wraps under itself -}
yamlLine : Int -> List (Html.Html Msg) -> String -> List (Html.Attribute Msg) -> Html.Html Msg
yamlLine indent tokens comment attrs =
    let
        ch n =
            String.fromInt n ++ "ch"
    in
    Html.div
        (attrs
            ++ [ Html.Attributes.style "padding-left" (ch (indent + 4))
        , Html.Attributes.style "text-indent" (ch -4)
        , Html.Attributes.style "white-space" "pre-wrap"
               , Html.Attributes.style "overflow-wrap" "anywhere"
               ]
        )
        (tokens
            ++ [ if comment == "" then
                    Html.text ""

                 else
                    Html.span [ Html.Attributes.class "comment", Html.Attributes.style "color" (cssColor commentColor), Html.Attributes.style "font-style" "italic" ] [ Html.text comment ]
               ]
        )


{-| A line without its indent: an item's dash, a key, a value. Keys are OpenAPI keywords,
primitives or schema names; the writer quotes any value with ": " in it, so the first ": "
ends the key. A member's key drills into it, as in the Example tab, and a $ref goes to the
schema it names. -}
yamlTokens : Maybe LineLink -> String -> List (Html.Html Msg)
yamlTokens link body =
    if String.startsWith "- " body then
        Html.text "- " :: yamlTokens link (String.dropLeft 2 body)

    else if String.startsWith "'" body || String.startsWith "\"" body then
        [ yamlValue body ]

    else
        case String.indexes ": " body of
            i :: _ ->
                let
                    value =
                        String.dropLeft (i + 2) body
                in
                yamlKey link (String.left i body)
                    ++ [ Html.text ": "
                       , case link of
                            Just (GoTo name) ->
                                clickable linkBlue (Select name) ("Go to " ++ name) value

                            _ ->
                                yamlValue value
                       ]

            [] ->
                if String.endsWith ":" body then
                    yamlKey link (String.dropRight 1 body) ++ [ Html.text ":" ]

                else
                    [ yamlValue body ]


yamlKey : Maybe LineLink -> String -> List (Html.Html Msg)
yamlKey link k =
    case link of
        Just (DrillIn parent) ->
            [ clickable schemaKeyColor (Drill ("in:" ++ parent) k) ("Open " ++ k) k ]

        _ ->
            [ span
                (if List.member k openApiKeywords then
                    keywordColor

                 else if List.member k primitiveNames then
                    primitiveKeyColor

                 else
                    schemaKeyColor
                )
                k
            ]


clickable : Color -> Msg -> String -> String -> Html.Html Msg
clickable color msg title s =
    Html.span
        [ Html.Attributes.style "color" (cssColor color)
        , Html.Attributes.style "cursor" "pointer"
        , Html.Attributes.class "link"
        , Html.Attributes.title title
        , Html.Events.onClick msg
        ]
        [ Html.text s ]


yamlValue : String -> Html.Html msg
yamlValue v =
    if List.member v [ "true", "false", "null" ] || String.toFloat v /= Nothing then
        span literalColor v

    else if List.member v [ "{}", "[]", "|", "|-", "|+", ">", ">-", ">+" ] then
        Html.text v

    else
        span stringColor v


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
                        el [ Font.color primitiveKeyColor ] (text ("\"" ++ k ++ "\""))

                      else
                        el
                            [ pointer
                            , Font.color schemaKeyColor
                            , mouseOver [ Font.color linkHover ]
                            , htmlAttribute (Html.Attributes.class "link")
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
                            ++ [ el
                                [ pointer
                                , Font.color linkBlue
                                , mouseOver [ Font.color linkHover ]
                                , htmlAttribute (Html.Attributes.class "link")
                                , htmlAttribute (Html.Attributes.title ("Open " ++ schema ++ " here"))
                                , Events.onClick (OpenExampleAt path)
                                ]
                                (text ("{ … " ++ schema ++ " }"))
                               , text comma
                               ]
                        )
                    ]

                Nothing ->
                    [ lineOf (keyPart ++ [ el [ Font.color literalColor ] (text "null"), text comma ]) ]

        T.JString s ->
            [ lineOf (keyPart ++ [ el [ Font.color stringColor ] (text (E.encode 0 (E.string s) ++ comma)) ]) ]

        T.JNumber f ->
            [ lineOf (keyPart ++ [ el [ Font.color literalColor ] (text (String.fromFloat f ++ comma)) ]) ]

        T.JBool b ->
            [ lineOf
                (keyPart
                    ++ [ el [ Font.color literalColor ]
                            (text
                                (if b then
                                    "true"

                                 else
                                    "false"
                                )
                            )
                       , text comma
                       ]
                )
            ]



-- Changes


{-| The review before saving: the change log, and the edits, any of which can be taken back
with the edits that depend on it. Compared with another taxonomy instead, the edits that
would make the workspace match it, to bring in. -}
changesView : Model -> Tab -> Workspace -> List (Element Msg)
changesView model tab ws =
    let
        p =
            tab.params
    in
    [ row [ width fill, spacing 12 ]
        [ el [ Font.size 24, Font.semiBold ]
            (text
                (if p.compare == Nothing then
                    "Changes"

                 else
                    "Compare"
                )
            )
        , el [ alignRight ] (button [] (ShowChanges False) "Close")
        ]
    , compareChooser model tab ws
    ]
        ++ (case p.compare of
                Just other ->
                    comparedView tab.title (compareTitle model other) other ws.changes

                Nothing ->
                    ownChangesView tab.title ws
           )


{-| Compare with: the workspace's source (its own changes), the taxonomy repository's
default branch, the other open workspaces, or any branch, tag, commit or pull request -}
compareChooser : Model -> Tab -> Workspace -> Element Msg
compareChooser model tab ws =
    let
        p =
            tab.params

        ( owner, repo ) =
            taxonomyOwnerAndName model.gitHub

        defaultBranch =
            GitHub { owner = owner, repo = repo, ref = defaultBranchOf model.gitHub owner repo |> Maybe.withDefault "main" }

        others =
            (defaultBranch :: (Dict.values model.tabs |> List.filter (\x -> workspaceOf x /= Nothing) |> List.map .source))
                ++ (case p.compare of
                        Just c ->
                            [ c ]

                        Nothing ->
                            []
                   )
                |> List.filter ((/=) tab.source)
                |> List.foldl
                    (\src acc ->
                        if List.member src acc then
                            acc

                        else
                            acc ++ [ src ]
                    )
                    []

        selected =
            case ( ws.changes.compareOther, p.compare ) of
                ( True, _ ) ->
                    CompareOther

                ( False, Just c ) ->
                    CompareWith c

                ( False, Nothing ) ->
                    CompareSource
    in
    column [ spacing 8, width fill ]
        [ Input.radio [ spacing 6, Font.size 14, htmlAttribute (Html.Attributes.id "compare-with") ]
            { onChange = ChooseCompare
            , selected = Just selected
            , label = Input.labelAbove [ Font.size 12, Font.color grey, paddingXY 0 4 ] (text "Compare with")
            , options =
                Input.option CompareSource (text "Where it was opened: its own changes")
                    :: List.map (\src -> Input.option (CompareWith src) (text (compareLabel model src))) others
                    ++ [ Input.option CompareOther (text "Another branch, tag, commit or pull request…") ]
            }
        , if ws.changes.compareOther then
            column [ spacing 6, width fill, paddingEach { top = 0, bottom = 0, left = 32, right = 0 } ]
                [ sourceFields CompareForm model.gitHub ws.changes.compareForm "compare" "Compare"
                , paragraph [ Font.color grey, Font.size 12 ]
                    [ text "Paste a link to a GitHub branch into any field to fill all three, or a link to a pull request to compare with it." ]
                ]

          else
            none
        ]


{-| A source's tab, when its file is open -}
openTabOf : Source -> Model -> Maybe Tab
openTabOf source model =
    Dict.get (Route.dbName source) model.tabs
        |> Maybe.andThen
            (\tab ->
                if workspaceOf tab == Nothing then
                    Nothing

                else
                    Just tab
            )


{-| What a comparison is with, in words: an open workspace by its tab's title -}
compareTitle : Model -> Source -> String
compareTitle model src =
    case ( openTabOf src model, src ) of
        ( Just tab, _ ) ->
            tab.title

        ( Nothing, Local _ ) ->
            "a file that is no longer open"

        ( Nothing, Bundled ) ->
            "the bundled file"

        ( Nothing, GitHub g ) ->
            gitHubTitle model.gitHub g ++ " on GitHub"

        ( Nothing, Pull _ ) ->
            "pull request " ++ sourceTitle model.gitHub src


compareLabel : Model -> Source -> String
compareLabel model src =
    if openTabOf src model /= Nothing then
        compareTitle model src ++ " (open)"

    else
        case src of
            GitHub g ->
                if g.owner ++ "/" ++ g.repo == model.gitHub.taxonomyRepo then
                    g.ref ++ " of " ++ model.gitHub.taxonomyRepo

                else
                    compareTitle model src

            _ ->
                compareTitle model src


{-| The edits that would make the workspace match the other taxonomy, with boxes to choose
the ones to bring in -}
comparedView : String -> String -> Source -> ChangesPage -> List (Element Msg)
comparedView own title other page =
    [ fromTo own title
    , paragraph [ Font.color grey ]
        [ text ("The edits that would make " ++ own ++ " match " ++ title ++ ". Untick the ones to leave out; the edits that need one go with it.") ]
    , case page.compareError of
        Just e ->
            paragraph [ Font.color red ] [ text e ]

        Nothing ->
            none
    ]
        ++ (case page.compared of
                Just c ->
                    if c.with /= other then
                        [ el [ Font.color grey ] (text "Comparing…") ]

                    else if List.isEmpty c.changes.edits then
                        [ el [ Font.color grey ] (text ("Nothing to bring in: " ++ own ++ " matches " ++ title ++ ".")) ]

                    else
                        let
                            ticked =
                                List.length c.changes.edits - List.length page.unticked
                        in
                        [ section "Change log"
                            [ column [ spacing 6, width fill ] (List.map (\sentence -> paragraph [] [ text ("• " ++ sentence) ]) c.changes.log)
                            , button [] (CopyLog c.changes.log) "Copy as Markdown"
                            ]
                        , countedSection "Edits" (List.length c.changes.edits)
                            [ row [ spacing 12 ]
                                [ if ticked == 0 then
                                    el [ Font.color grey ] (text "No edits ticked.")

                                  else
                                    primaryButton BringIn
                                        ("Bring in "
                                            ++ (if ticked == 1 then
                                                    "1 edit"

                                                else
                                                    String.fromInt ticked ++ " edits"
                                               )
                                        )
                                , el [ Font.size 12, Font.color grey ] (text "This is one edit: Undo takes it back.")
                                ]
                            , column [ width fill, spacing 2 ]
                                (List.indexedMap
                                    (\i e ->
                                        el [ width fill, paddingXY 8 6 ]
                                            (Input.checkbox [ width fill ]
                                                { onChange = \_ -> ToggleCompared i
                                                , icon = Input.defaultCheckbox
                                                , checked = not (List.member i page.unticked)
                                                , label = Input.labelRight [ width fill ] (paragraph [] [ text (describeEdit e) ])
                                                }
                                            )
                                    )
                                    c.changes.edits
                                )
                            ]
                        ]

                Nothing ->
                    if page.compareError == Nothing then
                        [ el [ Font.color grey ] (text "Comparing…") ]

                    else
                        []
           )


{-| Which way a list of edits goes: what it starts from, and what applying them all gives.
Its own changes run from its source to the workspace; a comparison from the workspace to
the other side, since those are the edits Bring in applies here. -}
fromTo : String -> String -> Element Msg
fromTo from to =
    paragraph [ Font.size 16, htmlAttribute (Html.Attributes.id "diff-direction") ]
        [ el [ Font.color grey ] (text "From ")
        , el [ Font.semiBold ] (text from)
        , el [ Font.color grey ] (text " → to ")
        , el [ Font.semiBold ] (text to)
        ]


{-| The workspace's own changes, since it was opened -}
ownChangesView : String -> Workspace -> List (Element Msg)
ownChangesView title ws =
    [ fromTo
        (case ( ws.saved.pull, ws.saved.baseUnreadable ) of
            ( Just pr, False ) ->
                "where its branch left " ++ pr.baseRef

            _ ->
                "where it was opened"
        )
        title
    , case ws.changes.error of
        Just e ->
            paragraph [ Font.color red ] [ text e ]

        Nothing ->
            none
    ]
        ++ (case ws.changes.own of
                Nothing ->
                    [ el [ Font.color grey ] (text "Comparing…") ]

                Just c ->
                    if List.isEmpty c.edits then
                        [ el [ Font.color grey ] (text "No changes.") ]

                    else
                        [ section "Change log"
                            [ column [ spacing 6, width fill ] (List.map (\sentence -> paragraph [] [ text ("• " ++ sentence) ]) c.log)
                            , button [] (CopyLog c.log) "Copy as Markdown"
                            ]
                        , let
                            shown =
                                ws.changes.showEdits || ws.changes.confirmRevert /= Nothing
                          in
                          -- the log says it for the reader; the edits, one by one, are for taking one back
                          column [ width fill, spacing 8 ]
                            [ row [ spacing 12 ]
                                [ countedHeading "Edits" (List.length c.edits)
                                , if ws.changes.confirmRevert /= Nothing then
                                    none

                                  else if shown then
                                    actionLink linkBlue (ShowEdits False) "Hide"

                                  else
                                    actionLink linkBlue (ShowEdits True) "Show, to take one back"
                                ]
                            , if shown then
                                editsList ws.changes.confirmRevert c

                              else
                                none
                            ]
                        ]
           )


{-| The workspace's own edits, each of which can be taken back with those that need it -}
editsList : Maybe (List Int) -> Changes -> Element Msg
editsList confirmRevert c =
    column [ width fill, spacing 8 ]
      [ case confirmRevert of
          Just indexes ->
              column [ spacing 8, padding 12, width fill, Border.width 1, Border.color amber, Border.rounded 6 ]
                  [ paragraph []
                      [ text
                          (if List.length indexes == 1 then
                              "Take back the highlighted edit?"

                           else
                              "Take back the " ++ String.fromInt (List.length indexes) ++ " highlighted edits? The others depend on the one you chose."
                          )
                      ]
                  , paragraph [ Font.size 12, Font.color grey ] [ text "This is one edit: Undo brings them back." ]
                  , row [ spacing 8 ] [ button [] CancelRevert "Cancel", primaryButton ConfirmRevert "Take back" ]
                  ]

          Nothing ->
              none
      , column [ width fill, spacing 2 ]
          (List.indexedMap
              (\i e ->
                  let
                      marked =
                          Maybe.map (List.member i) confirmRevert |> Maybe.withDefault False
                  in
                  row
                      [ width fill
                      , spacing 12
                      , paddingXY 8 6
                      , Border.rounded 4
                      , htmlAttribute (Html.Attributes.class "ruled-row")
                      , Background.color
                          (if marked then
                              orangeTint
                           else
                              white
                          )
                      ]
                      [ paragraph [ width fill ] [ text (describeEdit e) ]
                      , rowAction red (AskRevert i) "Take back"
                      ]
              )
              c.edits
          )
      ]


{-| One edit of a diff in words. Diff edits name schemas. -}
describeEdit : D.Value -> String
describeEdit e =
    let
        str k =
            D.decodeValue (D.field k D.string) e |> Result.withDefault ""

        at path =
            D.decodeValue (D.at path D.string) e |> Result.withDefault ""

        constAt path =
            D.decodeValue (D.at path D.value) e |> Result.map (\v -> T.showConst (E.encode 0 v)) |> Result.withDefault ""

        quote t =
            if String.length t > 80 then
                "\u{201C}" ++ String.left 80 t ++ "…\u{201D}"

            else
                "\u{201C}" ++ t ++ "\u{201D}"

        reference verb =
            verb ++ " " ++ str "child" ++ " " ++ (if verb == "Add" then "to" else "from") ++ " " ++ str "parent" ++ " (" ++ relationLabel (str "relation") ++ ")"
    in
    case str "tag" of
        "CreateSchema" ->
            let
                refs =
                    D.decodeValue (D.field "references" (D.list (D.field "child" D.string))) e |> Result.withDefault []
            in
            "Create the " ++ kindLabel (str "kind") ++ " " ++ str "name" ++ (if List.isEmpty refs then "" else ", composing " ++ String.join ", " refs)

        "RenameSchema" ->
            "Rename " ++ str "id" ++ " to " ++ str "name"

        "DeleteSchema" ->
            "Delete " ++ str "id"

        "SetDescription" ->
            "Describe " ++ str "id" ++ ": " ++ quote (str "text")

        "SetUsageTips" ->
            "Usage tips of " ++ str "id" ++ ": " ++ quote (str "text")

        "SetDeprecated" ->
            if D.decodeValue (D.field "deprecated" D.bool) e == Ok True then
                "Deprecate " ++ str "id"

            else
                "No longer deprecate " ++ str "id"

        "AddReference" ->
            reference "Add"

        "RemoveReference" ->
            reference "Remove"

        "SetRelation" ->
            "Make " ++ str "parent" ++ "'s " ++ relationLabel (str "from") ++ " " ++ relationLabel (str "to")

        "UpsertItemTypeProperty" ->
            "Declare " ++ at [ "property", "prop" ] ++ " on " ++ str "id" ++ " as " ++ at [ "property", "json_type" ]

        "RemoveItemTypeProperty" ->
            "Remove " ++ str "prop" ++ " from " ++ str "id"

        "UpsertEnumConst" ->
            "Enumeration constant " ++ constAt [ "constant", "const" ] ++ " of " ++ str "id" ++ "'s " ++ at [ "constant", "field" ] ++ ": " ++ quote (at [ "constant", "title" ])

        "RemoveEnumConst" ->
            "Remove enumeration constant " ++ constAt [ "const" ] ++ " from " ++ str "id" ++ "'s " ++ str "field"

        "UpsertEnumConstProp" ->
            "When " ++ str "id" ++ "'s " ++ str "field" ++ " is " ++ constAt [ "const" ] ++ ", constrain " ++ at [ "constraint", "prop" ]

        "RemoveEnumConstProp" ->
            "When " ++ str "id" ++ "'s " ++ str "field" ++ " is " ++ constAt [ "const" ] ++ ", stop constraining " ++ str "prop"

        tag ->
            tag
