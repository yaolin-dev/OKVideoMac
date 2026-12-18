import AppKit
import CoreGraphics
guard CommandLine.arguments.count == 2 else { fatalError("Supply an owner-only evidence directory outside the repository") }
let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
var handled = Set<String>()
func capture(_ name: String) -> [String:Any]? {
 let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
 for item in windows {
  guard (item[kCGWindowOwnerName as String] as? String)=="PIPAgent",let id=item[kCGWindowNumber as String] as? UInt32,
   let cg=CGWindowListCreateImage(.null,.optionIncludingWindow,id,[.boundsIgnoreFraming,.bestResolution]) else {continue}
  let width=cg.width,height=cg.height;var bytes=[UInt8](repeating:0,count:width*height*4)
  bytes.withUnsafeMutableBytes { ptr in
   let context=CGContext(data:ptr.baseAddress,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue|CGBitmapInfo.byteOrder32Big.rawValue)!
   context.draw(cg,in:CGRect(x:0,y:0,width:width,height:height))
  }
  var purple=0,green=0,cyan=0
  for y in stride(from:0,to:height,by:4) {for x in stride(from:0,to:width,by:4) {
   let i=(y*width+x)*4,r=Int(bytes[i]),g=Int(bytes[i+1]),b=Int(bytes[i+2])
   if r>25 && r<115 && g<65 && b>50 {purple += 1}
   if r<110 && g>120 && b<135 {green += 1}
   if r<160 && g>175 && b>175 && g*2>r*3 && b*2>r*3 {cyan += 1}
  }}
  if purple>300 && green>60 && cyan>150 {
   let data=NSBitmapImageRep(cgImage:cg).representation(using:.png,properties:[:])!
   try? data.write(to:out.appendingPathComponent(name+".png"))
   return ["verified":true,"purpleVideoPixels":purple,"greenVideoPixels":green,"cyanDanmakuPixels":cyan,"width":width,"height":height]
  }
 }
 return nil
}
let deadline=Date().addingTimeInterval(600)
while Date()<deadline {
 if let data=try? Data(contentsOf:out.appendingPathComponent("request.json")),let request=(try? JSONSerialization.jsonObject(with:data)) as? [String:String],let name=request["name"],!handled.contains(name),let result=capture(name) {
  let data=try JSONSerialization.data(withJSONObject:result,options:.prettyPrinted)
  try data.write(to:out.appendingPathComponent(name+".json"),options:.atomic);handled.insert(name)
 }
 Thread.sleep(forTimeInterval:0.08)
}
