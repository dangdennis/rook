use std::sync::OnceLock;

use prost_reflect::{
    prost::Message, DescriptorPool, DynamicMessage, MethodDescriptor, ServiceDescriptor, Value,
};

const SERVICE_NAME: &str = "temporal.api.workflowservice.v1.WorkflowService";
static SERVICE: OnceLock<Option<ServiceDescriptor>> = OnceLock::new();

fn descriptor(method: &str) -> Result<MethodDescriptor, String> {
    match method {
        "PollWorkflowTaskQueue"
        | "RespondWorkflowTaskCompleted"
        | "PollActivityTaskQueue"
        | "RespondActivityTaskCompleted"
        | "RespondActivityTaskFailed" => {}
        _ => return Err("unsupported Temporal worker method".into()),
    }
    let service = SERVICE.get_or_init(|| {
        DescriptorPool::decode(include_bytes!("temporal.protoset").as_slice())
            .ok()?
            .get_service_by_name(SERVICE_NAME)
    });
    service
        .as_ref()
        .and_then(|service| service.methods().find(|desc| desc.name() == method))
        .ok_or_else(|| "invalid bundled Temporal worker descriptor".into())
}

pub(super) fn encode(method: &str, json: &str) -> Result<Vec<u8>, String> {
    let mut reader = serde_json::Deserializer::from_str(json);
    let message = DynamicMessage::deserialize(descriptor(method)?.input(), &mut reader)
        .map_err(|_| "invalid Temporal request JSON")?;
    reader.end().map_err(|_| "invalid Temporal request JSON")?;
    Ok(message.encode_to_vec())
}

fn has_unknown_fields(message: &DynamicMessage) -> bool {
    fn unknown(value: &Value) -> bool {
        match value {
            Value::Message(message) => has_unknown_fields(message),
            Value::List(values) => values.iter().any(unknown),
            Value::Map(entries) => entries.values().any(unknown),
            _ => false,
        }
    }
    message.unknown_fields().next().is_some() || message.fields().any(|(_, value)| unknown(value))
}

pub(super) fn decode(method: &str, bytes: &[u8]) -> Result<String, String> {
    let message = DynamicMessage::decode(descriptor(method)?.output(), bytes)
        .map_err(|_| "invalid Temporal response protobuf")?;
    if has_unknown_fields(&message) {
        return Err("unsupported Temporal response field".into());
    }
    serde_json::to_string(&message).map_err(|_| "invalid Temporal response JSON".into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn worker_accepts_only_its_rpc_methods_and_valid_requests() {
        for method in [
            "PollWorkflowTaskQueue",
            "RespondWorkflowTaskCompleted",
            "PollActivityTaskQueue",
            "RespondActivityTaskCompleted",
            "RespondActivityTaskFailed",
        ] {
            assert_eq!(encode(method, "{}").unwrap(), Vec::<u8>::new());
            assert_eq!(decode(method, &[]).unwrap(), "{}");
        }
        assert!(encode("TerminateWorkflowExecution", "{}").is_err());
        assert!(encode("PollActivityTaskQueue", r#"{"unknown":true}"#).is_err());
        assert!(encode("PollActivityTaskQueue", "{}{}").is_err());
        assert!(decode("PollWorkflowTaskQueue", &[0xff]).is_err());
        assert!(decode("PollWorkflowTaskQueue", &[0x80, 0x7d, 1]).is_err());
        assert!(decode("PollWorkflowTaskQueue", &[0x42, 3, 0x80, 0x7d, 1]).is_err());
    }

    #[test]
    fn poll_preserves_opaque_tokens_and_history_ids() {
        let method = "PollWorkflowTaskQueue";
        let response = json!({
            "taskToken": "/wA=",
            "nextPageToken": "AP8=",
            "history": {"events": [{
                "eventId": "9007199254740993",
                "eventType": "EVENT_TYPE_WORKFLOW_EXECUTION_SIGNALED",
                "workflowExecutionSignaledEventAttributes": {"signalName": "approve"}
            }]}
        });
        let msg =
            DynamicMessage::deserialize(descriptor(method).unwrap().output(), response.clone())
                .unwrap();
        let decoded: serde_json::Value =
            serde_json::from_str(&decode(method, &msg.encode_to_vec()).unwrap()).unwrap();
        assert_eq!(decoded, response);
        assert_eq!(
            encode("RespondActivityTaskCompleted", r#"{"taskToken":"/wA="}"#).unwrap(),
            [0x0a, 2, 0xff, 0],
        );
    }
}
