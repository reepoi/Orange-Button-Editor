port module Ports exposing (fromBridge, toBridge, userChanged)

{-| The ports to the bridge (design doc, Architecture, Port protocol): requests go out on
toBridge and each is answered on fromBridge. userChanged is not an answer: it says who is signed
in, or null, when another tab signed in or out or the sign-in ended.
-}

import Json.Encode exposing (Value)


port toBridge : Value -> Cmd msg


port fromBridge : (Value -> msg) -> Sub msg


port userChanged : (Value -> msg) -> Sub msg
