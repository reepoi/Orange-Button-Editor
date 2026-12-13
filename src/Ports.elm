port module Ports exposing (fromBridge, toBridge)

{-| The two ports to the bridge (design doc, Architecture, Port protocol). -}

import Json.Encode exposing (Value)


port toBridge : Value -> Cmd msg


port fromBridge : (Value -> msg) -> Sub msg
