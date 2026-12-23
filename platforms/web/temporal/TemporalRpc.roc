import Host

## Bounded Temporal worker RPCs on the native web platform.
TemporalRpc :: [].{

	## Call a supported WorkflowService method with its protobuf JSON request.
	call! : Str, Str => Try(Str, [Transport])
	call! = |method, json| {
		response = Host.temporal_rpc!(method, json)
		if response.is_empty() {
			Err(Transport)
		} else {
			Ok(response)
		}
	}
}
