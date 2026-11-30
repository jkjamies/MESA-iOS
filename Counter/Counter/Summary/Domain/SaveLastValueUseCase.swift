/*
 * Copyright 2026 Jason Jamieson
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

import Foundation
import Strata

/// Use Case to save the last value.
/// Extends StrataInteractor with built-in inProgress state.
public final class SaveLastValueUseCase: StrataInteractor<Int, Void>, @unchecked Sendable {

    private let repository: SummaryRepository

    public init(repository: SummaryRepository) {
        self.repository = repository
        super.init()
    }

    override public func doWork(params: Int) async -> StrataResult<Void> {
        return await executeCatching(params: params) { val in
            try await repository.saveValue(val)
        }
    }
}
