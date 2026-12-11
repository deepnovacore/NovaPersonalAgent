import Foundation
@main struct ModelStreamChecks {
 static func main() throws {
  var events = [[String:Any]]()
  let stream = ModelStreamParser { events.append($0) }
  let text = "data: {\"choices\":[{\"delta\":{\"content\":\"你好\"}}]}\n\ndata: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"x\",\"function\":{\"name\":\"artifact_write\",\"arguments\":\"{}\"}}]}}]}\n\ndata: [DONE]\n\n"
  for byte in Data(text.utf8) { try stream.append(Data([byte])) }
  assert(stream.finished); assert(events.count == 2)
  assert(events.first?["content"] as? String == "你好")
  let response = stream.response()
  let message = (response["choices"] as! [[String:Any]])[0]["message"] as! [String:Any]
  assert(message["content"] as? String == "你好")
  assert((message["tool_calls"] as! [[String:Any]])[0]["id"] as? String == "x")
  assert(response["usage"] == nil)
  let counted = ModelStreamParser { _ in }
  try counted.append(Data("data: {\"choices\":[{\"delta\":{\"content\":\"a\"}}]}\n\ndata: {\"choices\":[],\"usage\":{\"prompt_tokens\":3,\"completion_tokens\":1}}\n\ndata: [DONE]\n\n".utf8))
  assert((counted.response()["usage"] as? [String:Any])?["prompt_tokens"] as? Int == 3)
  let truncated = ModelStreamParser { _ in }
  do { try truncated.append(Data("data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"length\"}]}\n\n".utf8)); fatalError("truncation accepted") } catch let error as LocalAgentError { assert(error.code == "model_output_limit") }
  var reasoningEvents = [[String:Any]]()
  let reasoningStream = ModelStreamParser { reasoningEvents.append($0) }
  let reasoningText = "data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"想\"}}]}\n\ndata: {\"choices\":[{\"delta\":{\"reasoning\":\"法\"}}]}\n\ndata: {\"choices\":[{\"delta\":{\"content\":\"答\"}}]}\n\ndata: [DONE]\n\n"
  for byte in Data(reasoningText.utf8) { try reasoningStream.append(Data([byte])) }
  assert(reasoningStream.finished); assert(reasoningEvents.count == 3)
  assert(reasoningEvents[0]["reasoning"] as? String == "想")
  assert(reasoningEvents[1]["reasoning"] as? String == "法")
  assert(reasoningEvents[2]["content"] as? String == "答")
  let reasoningMessage = (reasoningStream.response()["choices"] as! [[String:Any]])[0]["message"] as! [String:Any]
  assert(reasoningMessage["content"] as? String == "答")
  assert(reasoningMessage["reasoning_content"] as? String == "想法")
  let big = String(repeating: "x", count: 512 * 1024 + 1)
  let oversized = ModelStreamParser { _ in }
  do { try oversized.append(Data("data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"\(big)\"}}]}\n\n".utf8)); fatalError("oversized reasoning accepted") } catch let error as LocalAgentError { assert(error.code == "model_response_too_large") }
  var responseEvents = [[String:Any]]()
  let responses = ModelStreamParser(responses: true) { responseEvents.append($0) }
  for event: [String:Any] in [
    ["type":"response.output_text.delta","delta":"hello"],
    ["type":"response.output_item.done","item":["type":"reasoning","id":"r","encrypted_content":"opaque","summary":[]]],
    ["type":"response.output_item.done","item":["type":"reasoning","id":"r2","summary":[["type":"summary_text","text":"先想"]]]],
    ["type":"response.output_item.done","item":["type":"function_call","id":"f","call_id":"call","name":"lookup","arguments":"{}"]],
    ["type":"response.completed","response":["status":"completed"]]
  ] {
    let json = String(data:try JSONSerialization.data(withJSONObject:event),encoding:.utf8)!
    for byte in Data("data: \(json)\n\n".utf8) { try responses.append(Data([byte])) }
  }
  assert(responses.finished)
  let responseMessage = (responses.response()["choices"] as! [[String:Any]])[0]["message"] as! [String:Any]
  assert(responseMessage["content"] as? String == "hello")
  assert((responseMessage["_nova_response_items"] as! [[String:Any]]).count == 3)
  assert((responseMessage["tool_calls"] as! [[String:Any]])[0]["id"] as? String == "call")
  assert(responseEvents.contains { $0["reasoning"] as? String == "先想" })
  assert(responseMessage["reasoning_content"] as? String == "先想")
  let nullError = ModelStreamParser(responses:true) { _ in }
  try nullError.append(Data("data: {\"type\":\"response.output_text.delta\",\"delta\":\"ok\",\"error\":null}\n\ndata: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"error\":null}}\n\n".utf8))
  assert(nullError.finished)
  let errorEvent = ModelStreamParser(responses:true) { _ in }
  do { try errorEvent.append(Data("data: {\"type\":\"error\",\"error\":{\"code\":\"model_not_found\",\"message\":\"no\"}}\n\n".utf8)); fatalError("error event accepted") } catch let error as LocalAgentError { assert(error.code == "model_not_found") }
  let failedEvent = ModelStreamParser(responses:true) { _ in }
  do { try failedEvent.append(Data("data: {\"type\":\"response.failed\",\"response\":{\"error\":{\"code\":\"rate_limit_exceeded\"}}}\n\n".utf8)); fatalError("failed event accepted") } catch let error as LocalAgentError { assert(error.code == "rate_limit_exceeded") }
  let chatError = ModelStreamParser { _ in }
  do { try chatError.append(Data("data: {\"error\":{\"message\":\"x\"}}\n\n".utf8)); fatalError("chat error accepted") } catch let error as LocalAgentError { assert(error.code == "model_response_failed") }
  let incompleteResponses = ModelStreamParser(responses:true) { _ in }
  do { try incompleteResponses.append(Data("data: [DONE]\n\n".utf8)); fatalError("premature done accepted") } catch { }
  print("Model stream: split UTF8, incremental text/tools, reasoning, final response and truncation passed")
 }
}
