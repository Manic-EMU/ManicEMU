/*
 Copyright (c) 2012-2019, Pierre-Olivier Latour
 All rights reserved.
 
 Redistribution and use in source and binary forms, with or without
 modification, are permitted provided that the following conditions are met:
 * Redistributions of source code must retain the above copyright
 notice, this list of conditions and the following disclaimer.
 * Redistributions in binary form must reproduce the above copyright
 notice, this list of conditions and the following disclaimer in the
 documentation and/or other materials provided with the distribution.
 * The name of Pierre-Olivier Latour may not be used to endorse
 or promote products derived from this software without specific
 prior written permission.
 
 THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
 ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
 WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
 DISCLAIMED. IN NO EVENT SHALL PIERRE-OLIVIER LATOUR BE LIABLE FOR ANY
 DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
 (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
 LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
 ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
 SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 */

var ENTER_KEYCODE = 13;

var _path = null;
var _pendingReloads = [];
var _reloadingDisabled = 0;
var _movePath = "/";
var _transferSource = null;
var _transfer = null;

function formatFileSize(bytes) {
  if (bytes >= 1000000000) {
    return (bytes / 1000000000).toFixed(2) + ' GB';
  }
  if (bytes >= 1000000) {
    return (bytes / 1000000).toFixed(2) + ' MB';
  }
  return (bytes / 1000).toFixed(2) + ' KB';
}

function _showError(message, textStatus, errorThrown) {
  $("#alerts").prepend(tmpl("template-alert", {
    level: "danger",
    title: (errorThrown != "" ? errorThrown : textStatus) + ": ",
    description: message
  }));
}

function _responseBody(jqXHR) {
  if (jqXHR.responseJSON) {
    return jqXHR.responseJSON;
  }
  try {
    return JSON.parse(jqXHR.responseText);
  } catch (error) {
    return null;
  }
}

function _failureText(jqXHR, textStatus, errorThrown) {
  var body = _responseBody(jqXHR);
  if (body && body.error) {
    return body.error;
  }
  return (errorThrown != "" ? errorThrown : textStatus);
}

function _directoryKey(path) {
  if (!path || path == "/") {
    return "/";
  }
  if (path.charAt(path.length - 1) == "/") {
    return path.slice(0, -1);
  }
  return path;
}

function _parentDirectory(path) {
  var trimmed = _directoryKey(path);
  var slash = trimmed.lastIndexOf("/");
  if (slash <= 0) {
    return "/";
  }
  return trimmed.slice(0, slash) + "/";
}

function _disableReloads() {
  _reloadingDisabled += 1;
}

function _enableReloads() {
  _reloadingDisabled -= 1;
  
  if (_pendingReloads.length > 0) {
    _reload(_pendingReloads.shift());
  }
}

function _reload(path) {
  if (_reloadingDisabled) {
    if ($.inArray(path, _pendingReloads) < 0) {
      _pendingReloads.push(path);
    }
    return;
  }
  
  _disableReloads();
  $.ajax({
    url: 'list',
    type: 'GET',
    data: {path: path},
    dataType: 'json'
  }).fail(function(jqXHR, textStatus, errorThrown) {
    _showError("Failed retrieving contents of \"" + path + "\"", textStatus, errorThrown);
  }).done(function(data, textStatus, jqXHR) {
    var scrollPosition = $(document).scrollTop();
    
    if (path != _path) {
      var breadcrumb = $("#path");
      breadcrumb.empty();
      if (path == "/") {
        breadcrumb.append($("<li class=\"active\"></li>").text(_device));
      } else {
        var root = $("<li><a></a></li>");
        root.find("a").text(_device);
        root.data("path", "/");
        breadcrumb.append(root);
        var components = path.split("/").slice(1, -1);
        for (var i = 0; i < components.length - 1; ++i) {
          var crumb = $("<li><a></a></li>");
          crumb.find("a").text(components[i]);
          crumb.data("path", "/" + components.slice(0, i + 1).join("/") + "/");
          breadcrumb.append(crumb);
        }
        breadcrumb.children("li").click(function(event) {
          var target = $(this).data("path");
          if (target) {
            _reload(target);
          }
          event.preventDefault();
        });
        breadcrumb.append($("<li class=\"active\"></li>").text(components[components.length - 1]));
      }
      _path = path;
    }
    
    $("#listing").empty();
    for (var i = 0, file; file = data[i]; ++i) {
      $(tmpl("template-listing", file)).data(file).appendTo("#listing");
    }
    
    $(".edit").editable(function(value, settings) { 
      var name = $(this).parent().parent().data("name");
      if (value != name) {
        var itemPath = $(this).parent().parent().data("path");
        $.ajax({
          url: 'move',
          type: 'POST',
          data: {oldPath: itemPath, newPath: _path + value},
          dataType: 'json'
        }).fail(function(jqXHR, textStatus, errorThrown) {
          _showError("Failed moving \"" + itemPath + "\" to \"" + _path + value + "\". " + _failureText(jqXHR, textStatus, errorThrown), "", "");
        }).always(function() {
          _reload(_path);
        });
      }
      return value;
    }, {
      onedit: function(settings, original) {
        _disableReloads();
      },
      onsubmit: function(settings, original) {
        _enableReloads();
      },
      onreset: function(settings, original) {
        _enableReloads();
      },
      tooltip: 'Click to rename...'
    });
    
    $(".button-download").click(function(event) {
      var itemPath = $(this).parent().parent().data("path");
      setTimeout(function() {
        window.location = "download?path=" + encodeURIComponent(itemPath);
      }, 0);
    });
    
    $(".button-open").click(function(event) {
      var itemPath = $(this).parent().parent().data("path");
      _reload(itemPath);
    });
    
    $(".button-move").click(function(event) {
      _openTransfer("move", $(this).parent().parent());
    });
    
    $(".button-copy").click(function(event) {
      _openTransfer("copy", $(this).parent().parent());
    });
    
    $(".button-delete").click(function(event) {
      var itemPath = $(this).parent().parent().data("path");
      $.ajax({
        url: 'delete',
        type: 'POST',
        data: {path: itemPath},
        dataType: 'json'
      }).fail(function(jqXHR, textStatus, errorThrown) {
        _showError("Failed deleting \"" + itemPath + "\"", textStatus, errorThrown);
      }).always(function() {
        _reload(_path);
      });
    });
    
    $(document).scrollTop(scrollPosition);
  }).always(function() {
    _enableReloads();
  });
}

function _openTransfer(action, row) {
  var itemPath = row.data("path");
  var isDirectory = itemPath.charAt(itemPath.length - 1) == "/";
  if (isDirectory) {
    itemPath = itemPath.slice(0, -1);
  }
  _transferSource = {
    action: action,
    path: itemPath,
    name: row.data("name"),
    isDirectory: isDirectory
  };
  $("#move-title").text(action == "copy" ? "Copy Item" : "Move Item");
  $("#move-confirm").text(action == "copy" ? "Copy Item" : "Move Item");
  $("#move-hint").text("Choose a destination folder.");
  $("#move-modal").modal("show");
  _loadMoveDirectory("/");
}

function _renderMovePath(path) {
  var list = $("#move-path");
  list.empty();
  if (path == "/") {
    list.append($("<li class=\"active\"></li>").text(_device));
    return;
  }
  var root = $("<li><a></a></li>");
  root.find("a").text(_device);
  root.data("path", "/");
  list.append(root);
  var components = path.split("/").slice(1, -1);
  for (var i = 0; i < components.length; ++i) {
    if (i == components.length - 1) {
      list.append($("<li class=\"active\"></li>").text(components[i]));
    } else {
      var item = $("<li><a></a></li>");
      item.find("a").text(components[i]);
      item.data("path", "/" + components.slice(0, i + 1).join("/") + "/");
      list.append(item);
    }
  }
  list.children("li").click(function(event) {
    var target = $(this).data("path");
    if (target) {
      _loadMoveDirectory(target);
    }
    event.preventDefault();
  });
}

function _loadMoveDirectory(path) {
  _movePath = path;
  _renderMovePath(path);
  $("#move-listing").empty();
  $.ajax({
    url: "list",
    type: "GET",
    data: {path: path},
    dataType: "json"
  }).fail(function(jqXHR, textStatus, errorThrown) {
    _showError("Failed retrieving contents of \"" + path + "\"", textStatus, errorThrown);
  }).done(function(data) {
    if (_movePath != path) {
      return;
    }
    var sourcePath = null;
    if (_transferSource && _transferSource.isDirectory) {
      sourcePath = _transferSource.path + "/";
    }
    var count = 0;
    for (var i = 0; i < data.length; ++i) {
      if (data[i].size != null) {
        continue;
      }
      if (sourcePath && data[i].path == sourcePath) {
        continue;
      }
      var row = $("<tr class=\"row-file move-folder\"><td class=\"column-icon\"><span class=\"glyphicon glyphicon-folder-close\"></span></td><td class=\"column-name\"><p></p></td></tr>");
      row.find("p").text(data[i].name);
      row.data("path", data[i].path);
      row.appendTo("#move-listing");
      count += 1;
    }
    if (count == 0) {
      $("#move-listing").append($("<tr class=\"row-file\"><td class=\"column-name\"><p>No folders</p></td></tr>"));
    }
    $("#move-listing .move-folder").click(function(event) {
      _loadMoveDirectory($(this).data("path"));
      event.preventDefault();
    });
  });
}

function _showConflict(isDirectory) {
  $("#conflict-file").toggle(!isDirectory);
  $("#conflict-folder").toggle(!!isDirectory);
  var kind = isDirectory ? "Folder" : "File";
  $("#conflict-message").text(kind + " \"" + _transfer.name + "\" already exists in that location.");
  $("#conflict-modal").modal("show");
}

function _requestTransfer(conflict) {
  var payload = {oldPath: _transfer.oldPath, newPath: _transfer.newPath};
  if (conflict) {
    payload.conflict = conflict;
  }
  var action = _transfer.action;
  $.ajax({
    url: action,
    type: "POST",
    data: payload,
    dataType: "json"
  }).done(function() {
    _reload(_path);
  }).fail(function(jqXHR, textStatus, errorThrown) {
    var body = _responseBody(jqXHR);
    if (jqXHR.status == 409 && body && body.exists) {
      _showConflict(!!body.directory);
      return;
    }
    _showError("Failed to " + action + " \"" + _transfer.name + "\". " + _failureText(jqXHR, textStatus, errorThrown), "", "");
    _reload(_path);
  });
}

function _beginTransfer() {
  if (!_transferSource) {
    return;
  }
  var parent = _parentDirectory(_transferSource.path);
  if (_directoryKey(_movePath) == _directoryKey(parent)) {
    $("#move-hint").text("Choose a different folder.");
    return;
  }
  var destination = _movePath.charAt(_movePath.length - 1) == "/" ? _movePath : _movePath + "/";
  _transfer = {
    action: _transferSource.action,
    oldPath: _transferSource.path,
    newPath: destination + _transferSource.name,
    name: _transferSource.name,
    isDirectory: _transferSource.isDirectory
  };
  $.ajax({
    url: "list",
    type: "GET",
    data: {path: destination},
    dataType: "json"
  }).done(function(data) {
    var existing = null;
    for (var i = 0; i < data.length; ++i) {
      if (data[i].name == _transfer.name) {
        existing = data[i];
        break;
      }
    }
    $("#move-modal").modal("hide");
    if (!existing) {
      _requestTransfer(null);
      return;
    }
    var existingIsDirectory = existing.size == null;
    if (existingIsDirectory != _transfer.isDirectory) {
      _showError("A file and a folder can't share the same name.", "", "");
      return;
    }
    _showConflict(_transfer.isDirectory);
  }).fail(function(jqXHR, textStatus, errorThrown) {
    _showError("Failed retrieving contents of \"" + destination + "\"", textStatus, errorThrown);
  });
}

$(document).ready(function() {
  
  // Workaround Firefox and IE not showing file selection dialog when clicking on "upload-file" <button>
  // Making it a <div> instead also works but then it the button doesn't work anymore with tab selection or accessibility
  $("#upload-file").click(function(event) {
    $("#fileupload").click();
  });
  
  // Prevent event bubbling when using workaround above
  $("#fileupload").click(function(event) {
    event.stopPropagation();
  });
  
  $("#fileupload").fileupload({
    dropZone: $(document),
    pasteZone: null,
    autoUpload: true,
    sequentialUploads: true,
    
    url: 'upload',
    type: 'POST',
    dataType: 'json',
    
    start: function(e) {
      $(".uploading").show();
    },
    
    stop: function(e) {
      $(".uploading").hide();
    },
    
    add: function(e, data) {
      var file = data.files[0];
      data.formData = {
        path: _path
      };
      data.context = $(tmpl("template-uploads", {
        path: _path + file.name
      })).appendTo("#uploads");
      var jqXHR = data.submit();
      data.context.find("button").click(function(event) {
        jqXHR.abort();
      });
    },
    
    progress: function(e, data) {
      var progress = parseInt(data.loaded / data.total * 100, 10);
      data.context.find(".progress-bar").css("width", progress + "%");
    },
    
    done: function(e, data) {
      _reload(_path);
    },
    
    fail: function(e, data) {
      var file = data.files[0];
      if (data.errorThrown != "abort") {
        _showError("Failed uploading \"" + file.name + "\" to \"" + _path + "\"", data.textStatus, data.errorThrown);
      }
    },
    
    always: function(e, data) {
      data.context.remove();
    },
    
  });
  
  $("#create-input").keypress(function(event) {
    if (event.keyCode == ENTER_KEYCODE) {
      $("#create-confirm").click();
    };
  });
  
  $("#create-modal").on("shown.bs.modal", function(event) {
    $("#create-input").focus();
    $("#create-input").select();
  });
  
  $("#create-folder").click(function(event) {
    $("#create-input").val("Untitled folder");
    $("#create-modal").modal("show");
  });
  
  $("#create-confirm").click(function(event) {
    $("#create-modal").modal("hide");
    var name = $("#create-input").val();
    if (name != "") {
      $.ajax({
        url: 'create',
        type: 'POST',
        data: {path: _path + name},
        dataType: 'json'
      }).fail(function(jqXHR, textStatus, errorThrown) {
        _showError("Failed creating folder \"" + name + "\" in \"" + _path + "\"", textStatus, errorThrown);
      }).always(function() {
        _reload(_path);
      });
    }
  });
  
  $("#move-confirm").click(function(event) {
    _beginTransfer();
  });
  
  $("#conflict-overwrite").click(function(event) {
    $("#conflict-modal").modal("hide");
    _requestTransfer("overwrite");
  });
  
  $("#conflict-keep").click(function(event) {
    $("#conflict-modal").modal("hide");
    _requestTransfer("keep");
  });
  
  $("#conflict-merge").click(function(event) {
    $("#conflict-modal").modal("hide");
    _requestTransfer("merge");
  });
  
  $("#conflict-replace").click(function(event) {
    $("#conflict-modal").modal("hide");
    _requestTransfer("replace");
  });
  
  $("#reload").click(function(event) {
    _reload(_path);
  });
  
  _reload("/");
  
});
